import { object, ProtocolError, text } from '../protocol.ts'
import type { ReviewRecipient } from './reviews.ts'

export interface OrchestratorSource {
	project(id: string): Promise<{ id: string; name: string; archived: boolean }>
	session(id: string): Promise<{ id: string; taskId: string | null; archived: boolean } | undefined>
	task(id: string): Promise<{ id: string; projectId: string | null; archived: boolean } | undefined>
	recipients(taskId: string): Promise<ReviewRecipient[]>
}

export function createOrchestrator(source: OrchestratorSource, starter: string) {
	async function validate(input: unknown) {
		const params = object(input),
			projectId = text(params.projectId),
			sessionId = text(params.sessionId)
		const [project, session] = await Promise.all([source.project(projectId), source.session(sessionId)])
		const task = session?.taskId ? await source.task(session.taskId) : undefined
		if (
			project.id !== projectId ||
			project.archived ||
			!session ||
			session.id !== sessionId ||
			session.archived ||
			!task ||
			task.id !== session.taskId ||
			task.archived ||
			task.projectId !== projectId
		)
			throw new ProtocolError(
				-32004,
				'Could not open this orchestrator. Choose an active session in this project or clear its local association.',
			)
		const recipient = (await source.recipients(task.id)).find(
			(row) => row.id === sessionId && row.taskId === task.id && row.eligible,
		)
		if (!recipient)
			throw new ProtocolError(
				-32004,
				'Could not use this orchestrator. Wait for a starting session to become available, then select it again, or choose another session you can prompt in this project.',
			)
		return { projectId, project: project.name, taskId: task.id, sessionId, session: recipient.name }
	}
	return {
		validate,
		async instructions(input: unknown) {
			return { ...(await validate(input)), text: starter }
		},
	}
}
