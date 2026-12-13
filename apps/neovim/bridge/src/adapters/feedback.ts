import type { Session } from '../../../../../packages/db/src/tables/sessions.ts'
import type { ReviewRecipient } from '../services/reviews.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

// Matches the web delivery status and computeSessionPermissions rules without importing React.
export function reviewRecipient(
	row: Session,
	accountId: string,
	canEditTask: boolean,
	multiplayerEnabled: boolean,
	now = Date.now(),
): ReviewRecipient {
	const grant =
		multiplayerEnabled &&
		row.multiplayer_prompting_user_ids.includes(accountId) &&
		row.multiplayer_prompting_started_at !== null &&
		row.multiplayer_prompting_started_at <= BigInt(now) &&
		(row.multiplayer_prompting_expires_at === null || row.multiplayer_prompting_expires_at > BigInt(now))
	return {
		id: row.id,
		taskId: row.task_id ?? '',
		name: (row.summary || row.id).replace(/[\r\n]/g, ' '),
		status: row.status,
		activity: Math.max(Number(row.last_activity_at ?? 0), Number(row.updated_at), Number(row.created_at)),
		eligible:
			!row.archived &&
			canEditTask &&
			(row.created_by === accountId || grant) &&
			[
				'running',
				'needs_approval',
				'waiting_for_usage_limit',
				'ready_for_input',
				'interrupted',
				'failed',
				'lost',
			].includes(row.status),
	}
}
export function feedbackRecipients(config: Config, token: () => Promise<string>, accountId: string) {
	return async (taskId: string) => {
		const client = apiClient(config.apiOrigin, await token()),
			options = { signal: AbortSignal.timeout(18_000) }
		const filter = { type: 'comparison' as const, field: ['task_id'], operator: 'eq' as const, value: taskId }
		const task = (await client.sync.tasks({ where: { ...filter, field: ['id'] }, limit: 1 }, options)).rows.find(
			(row) => row.id === taskId,
		)
		if (!task || task.archived) return []
		let canEdit = task.resource_owner_user_id === accountId
		if (!canEdit) {
			const [users, organizations] = await Promise.all([
				client.sync.taskUserAcls({ where: filter, limit: 1000 }, options),
				client.sync.taskOrganizationAcls({ where: filter, limit: 1000 }, options),
			])
			canEdit =
				users.rows.some((row) => row.subject_user_id === accountId && row.permission_level === 'edit') ||
				organizations.rows.some((row) => row.permission_level === 'edit')
		}
		const rows: Session[] = []
		for (let offset = 0; ; offset += 1000) {
			const page = await client.sync.sessions({ where: filter, limit: 1000, offset }, options)
			rows.push(...page.rows)
			if (page.rows.length < 1000) break
		}
		let multiplayerEnabled = false
		if (
			rows.some((row) => row.created_by !== accountId && row.multiplayer_prompting_user_ids.includes(accountId))
		) {
			multiplayerEnabled = (await client.auth.admin.organizations.settings.get({}, options))
				.multiplayerPromptingEnabled
		}
		return rows
			.filter((row) => row.task_id === taskId)
			.map((row) => reviewRecipient(row, accountId, canEdit, multiplayerEnabled))
	}
}
