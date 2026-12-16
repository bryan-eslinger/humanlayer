import { setTimeout } from 'node:timers/promises'

import type { Entity } from '../protocol.ts'
import { ProtocolError, text } from '../protocol.ts'
import { projectRequests, requestEntities, type RequestDetail } from '../services/attention.ts'
import type { OverviewSource } from '../services/overview.ts'
import type { Config } from './config.ts'
import type { hostSource } from './hosts.ts'
import { Shape } from './shapes.ts'

type Row = Record<string, unknown>

// Plain-fetch shapes preserve string booleans; unknown values must not grant visibility.
function boolean(value: unknown): boolean | undefined {
	if (value === true || value === 'true') return true
	if (value === false || value === 'false') return false
	return undefined
}

const labels = {
	draft: 'Draft',
	ready_for_launch: 'Queued',
	waiting_for_workspace: 'Preparing workspace',
	launching: 'Starting',
	resuming: 'Starting',
	running: 'Running',
	ready_for_input: 'Idle',
	needs_approval: 'Needs approval',
	interrupt_requested: 'Interrupting',
	interrupted: 'Interrupted',
	failed: 'Failed',
	lost: 'Stalled',
	waiting_for_usage_limit: 'Waiting for usage limit',
	finished: 'Finished',
}

export function normalize(projects: Row[], tasks: Row[], sessions: Row[], accountId: string): Entity[] {
	const participated = new Set(sessions.filter((row) => row.created_by === accountId).map((row) => row.task_id))
	const eligible = tasks.filter((row) => {
		const owned = row.resource_owner_user_id === accountId
		return (
			boolean(row.archived) === false &&
			typeof row.id === 'string' &&
			(boolean(row.is_draft) === false || owned) &&
			(owned || participated.has(row.id))
		)
	})
	const taskIds = new Set(eligible.map((row) => row.id))
	return [
		...projects
			.filter((row) => boolean(row.archived) === false)
			.map((row): Entity => ({ kind: 'project', id: text(row.id), name: text(row.name) })),
		...eligible.map((row): Entity => {
			const task: Extract<Entity, { kind: 'task' }> = {
				kind: 'task',
				id: text(row.id),
				name: text(row.name),
				projectId: typeof row.project_id === 'string' ? row.project_id : null,
			}
			if (typeof row.slug === 'string') task.slug = row.slug
			return task
		}),
		...sessions
			.filter((row) => boolean(row.archived) === false && taskIds.has(row.task_id))
			.map((row): Entity => {
				const entity: Extract<Entity, { kind: 'session' }> = {
					kind: 'session',
					id: text(row.id),
					taskId: text(row.task_id),
					name: typeof row.title === 'string' ? row.title : 'Untitled session',
					status: Object.entries(labels).find(([key]) => key === row.status)?.[1] ?? 'Unknown status',
					hostId: text(row.host_id),
				}
				if (typeof row.summary === 'string' && row.summary.trim()) entity.activity = row.summary
				if (row.last_activity_at != null && Number.isFinite(Number(row.last_activity_at)))
					entity.lastActivityAt = Number(row.last_activity_at)
				return entity
			}),
	]
}

export function overviewSource(
	config: Config,
	token: () => Promise<string>,
	accountId: string,
	attention?: (requests: RequestDetail[]) => void,
	hosts?: ReturnType<typeof hostSource>,
): OverviewSource {
	return {
		async follow(signal, publish) {
			attention?.([])
			signal.addEventListener('abort', () => attention?.([]), { once: true })
			const { apiClient } = await import('./api.ts')
			const tasks = new Shape(`${config.syncOrigin}/v2/tasks`)
			const sessions = new Shape(`${config.syncOrigin}/v2/sessions`)
			const approvals = attention ? new Shape(`${config.syncOrigin}/v2/approvals`) : undefined
			const queue = new Shape(`${config.syncOrigin}/v2/queued-messages/metadata`)
			let projects: Row[] | undefined
			let hostEntities: Entity[] = []
			const flush = () => {
				if (!signal.aborted && projects && tasks.ready && sessions.ready && (!approvals || approvals.ready)) {
					const entities = normalize(projects, tasks.current(), sessions.current(), accountId)
					if (queue.ready) {
						const counts = new Map<string, number>()
						for (const row of queue.current())
							if (row.status === 'pending' && typeof row.session_id === 'string')
								counts.set(row.session_id, (counts.get(row.session_id) ?? 0) + 1)
						for (const entity of entities)
							if (entity.kind === 'session') entity.queuedCount = counts.get(entity.id) ?? 0
					}
					const requests = projectRequests(approvals?.current() ?? [], entities)
					attention?.(requests)
					publish([...entities, ...requestEntities(requests), ...hostEntities])
				}
			}
			async function followShape(shape: Shape) {
				while (!signal.aborted) {
					await shape.poll(await token(), signal)
					flush()
				}
			}
			async function followProjects() {
				while (!signal.aborted) {
					const result = await apiClient(config.apiOrigin, await token()).projects.v2.list(
						{ archived: false },
						{ signal },
					)
					projects = result.projects
					flush()
					await setTimeout(30_000, undefined, { signal })
				}
			}
			try {
				const followers = [followShape(tasks), followShape(sessions), followShape(queue), followProjects()]
				if (approvals) followers.push(followShape(approvals))
				if (hosts)
					followers.push(
						hosts.follow(signal, (next) => {
							hostEntities = next
							flush()
						}),
					)
				await Promise.all(followers)
			} catch (error) {
				if (!signal.aborted) attention?.([])
				if (
					error &&
					typeof error === 'object' &&
					'status' in error &&
					[401, 403].includes(Number(error.status))
				) {
					throw new ProtocolError(-32001, 'Log in again, then restart the bridge')
				}
				throw error
			}
		},
	}
}
