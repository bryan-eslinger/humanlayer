import type { ArtifactSource } from '../services/artifacts.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function safeArtifactUrl(value: string) {
	const url = new URL(value)
	if (url.protocol !== 'https:' || url.username || url.password) throw new Error('Could not open this artifact link')
	return url.href
}

export function artifactSource(config: Config, token: () => Promise<string>): ArtifactSource {
	const client = async () => apiClient(config.apiOrigin, await token())
	const options = () => ({ signal: AbortSignal.timeout(18_000) })
	return {
		async list(taskId, signal) {
			const api = await client(),
				rows = []
			for (let offset = 0; ; offset += 1000) {
				const page = await api.sync.v2.artifactsMetadata(
					{
						where: { type: 'comparison', field: ['task_id'], operator: 'eq', value: taskId },
						limit: 1000,
						offset,
					},
					{ signal: signal ? AbortSignal.any([signal, options().signal]) : options().signal },
				)
				for (const row of page.rows)
					if (row.task_id === taskId && !row.is_deleted && row.id)
						rows.push({ id: row.id, taskId, fileName: row.file_name, contentType: row.content_type ?? '' })
				if (page.rows.length < 1000) return rows
			}
		},
		async content(artifact, versionId, signal) {
			const api = await client()
			const readOptions = () => ({
				signal: signal ? AbortSignal.any([signal, options().signal]) : options().signal,
			})
			if (versionId) {
				const result = await api.artifacts.versions.get({ artifactId: artifact.id, versionId }, readOptions())
				return result.content
			}
			// Fetch a new signed link on every read, including a retry after expiration. Never attach CLI credentials to storage requests.
			for (let attempt = 0; attempt < 2; attempt++) {
				const result = await api.artifacts.get(
					{ taskId: artifact.taskId, fileName: artifact.fileName },
					readOptions(),
				)
				if (result.storageType === 'postgres') return result.content
				const response = await fetch(safeArtifactUrl(result.downloadUrl), {
					signal: readOptions().signal,
					credentials: 'omit',
					redirect: 'error',
				})
				if ((response.status === 401 || response.status === 403) && attempt === 0) continue
				if (!response.ok) break
				if (Number(response.headers.get('content-length')) > 8 * 1024 * 1024) break
				const content = await response.text()
				if (Buffer.byteLength(content) > 8 * 1024 * 1024) break
				return content
			}
			throw new Error('Could not download artifact text. Reopen the artifact to retry.')
		},
		async external(artifact) {
			if (config.appOrigin) return new URL(`/artifacts/${encodeURIComponent(artifact.id)}`, config.appOrigin).href
			const result = await (
				await client()
			).artifacts.get({ taskId: artifact.taskId, fileName: artifact.fileName }, options())
			if (result.storageType !== 's3')
				throw new Error(
					'Could not open this visual artifact. Configure appOrigin for your authenticated HumanLayer app.',
				)
			return safeArtifactUrl(result.downloadUrl)
		},
		versions: async (artifactId) => (await client()).artifacts.versions.list({ artifactId }, options()),
	}
}
