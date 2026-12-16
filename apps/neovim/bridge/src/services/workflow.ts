import { LaunchSessionInputSchema } from '@humanlayer/riptide-api-contract/api/sessions/launch'
import { CreateSessionV2InputSchema } from '@humanlayer/riptide-api-contract/api/sessions/v2/create'
import { uuidv7 } from 'uuidv7'

import { RPI_SKILLS as skills } from '../../../../../packages/ui/src/constants/rpi-skill-metadata.ts'
import { object, ProtocolError, text } from '../protocol.ts'
import { launchSettings } from './launch-settings.ts'
import type { TaskSource } from './tasks.ts'

export interface WorkflowTask {
	id: string
	slug: string | null
	workflowType: string
	worktreeTiming: string
	projectId: string | null
	workspaceId: string | null
	archived: boolean
}
export interface WorkflowSession {
	id: string
	taskId: string
	createdAt: number
	archived: boolean
	labels: string[]
	hostId: string
	workingDirectory: string
	suggestion?: string
}
export interface WorkflowSource {
	task(id: string): Promise<WorkflowTask | undefined>
	sessions(taskId: string): Promise<WorkflowSession[]>
	launch(input: ReturnType<typeof LaunchSessionInputSchema.parse>): Promise<string>
	create(input: ReturnType<typeof CreateSessionV2InputSchema.parse>): Promise<string>
}
type PreparedLaunch =
	| { route: 'project'; launch: ReturnType<typeof CreateSessionV2InputSchema.parse> }
	| { route: 'directory'; launch: ReturnType<typeof LaunchSessionInputSchema.parse> }
const sequences = {
	rpi: ['research-questions', 'research', 'design', 'structure', 'plan', 'implementation', 'describe-pr'],
	outline_only: ['research-questions', 'research', 'design', 'structure', 'implementation', 'describe-pr'],
	prd_tdd: [
		'research-questions',
		'research',
		'design-prd',
		'design-tdd',
		'structure',
		'implementation',
		'describe-pr',
	],
	oneshot: ['implementation', 'describe-pr'],
	freeform: [],
}
export function createWorkflow(source: WorkflowSource, tasks: TaskSource) {
	let generation = 0
	const prepared = new Map<
		string,
		{
			taskId: string
			sourceId: string
			target: string
			projectId: string | null
			input: PreparedLaunch
			state: 'prepared' | 'pending' | 'created' | 'rejected' | 'unknown'
		}
	>()
	async function inspect(input: unknown) {
		const params = object(input),
			taskId = text(params.taskId)
		const task = await source.task(taskId)
		if (!task || task.archived) throw new ProtocolError(-32004, 'Choose an accessible active task')
		const sessions = (await source.sessions(taskId)).filter((item) => item.taskId === taskId && !item.archived)
		const session =
			typeof params.sessionId === 'string'
				? sessions.find((item) => item.id === params.sessionId)
				: sessions.sort((a, b) => b.createdAt - a.createdAt || b.id.localeCompare(a.id))[0]
		if (!session) throw new ProtocolError(-32004, 'Open an existing task session before choosing the next step')
		const phases =
			Object.entries(sequences)
				.find(([name]) => name === task.workflowType)?.[1]
				.slice() ?? []
		if (phases.length && task.worktreeTiming === 'later' && task.workflowType !== 'oneshot')
			phases.splice(phases.indexOf('implementation'), 0, 'worktree-setup')
		const current = [...phases].reverse().find((phase) => session.labels.includes(`rpi:${phase}`))
		const suggested = skills.find((skill) => skill.skillId === session.suggestion)
		const target =
			suggested?.label.name ??
			(current && phases[phases.indexOf(current) + 1] ? `rpi:${phases[phases.indexOf(current) + 1]}` : undefined)
		const skill =
			suggested ??
			skills.find(
				(item) =>
					item.label.name === target &&
					(item.skillId.startsWith('create-') ||
						item.skillId ===
							(task.workflowType === 'rpi' || task.workflowType === 'oneshot'
								? 'implement-plan'
								: 'implement-outline') ||
						item.skillId === 'setup-worktree' ||
						item.skillId === 'describe-pr'),
			)
		const sibling = target
			? sessions
					.filter(
						(item) =>
							item.id !== session.id &&
							item.createdAt > session.createdAt &&
							item.labels.includes(target),
					)
					.sort((a, b) => a.createdAt - b.createdAt || a.id.localeCompare(b.id))[0]
			: undefined
		return {
			task,
			session,
			current: current ? `rpi:${current}` : null,
			next: skill
				? {
						label: skill.label.name,
						title: skill.label.title,
						command: `/${skill.name}`,
						sessionId: sibling?.id ?? null,
					}
				: null,
		}
	}
	return {
		inspect,
		async prepare(input: unknown) {
			const expected = generation,
				params = object(input),
				read = await inspect(params)
			if (read.next?.sessionId)
				return { outcome: 'existing', taskId: read.task.id, sessionId: read.next.sessionId }
			if (!read.next || params.target !== read.next.label)
				throw new ProtocolError(-32004, 'Refresh the workflow and choose its suggested next step')
			const hostId = text(params.hostId)
			if (!(await tasks.hosts()).some((host) => host.id === hostId && host.online))
				throw new ProtocolError(-32004, 'Connect the selected host before launching')
			const settings = launchSettings(await tasks.models(hostId), params)
			if (!read.task.slug || !/^[a-zA-Z0-9_-]+$/.test(read.task.slug))
				throw new ProtocolError(
					-32004,
					'This task has no safe artifact directory. Open a task with a valid slug.',
				)
			const sessionId = uuidv7(),
				eventId = uuidv7()
			const payload = {
				...settings,
				hostId,
				taskId: read.task.id,
				sessionId,
				eventId,
				title: `${read.next.title}: ${read.task.slug}`,
				text: `${read.next.command} .humanlayer/tasks/${read.task.slug}`,
			}
			if (params.prompt != null) {
				const prompt = text(params.prompt)
				if (prompt !== payload.text && !prompt.startsWith(payload.text + '\n'))
					throw new ProtocolError(
						-32602,
						'Keep the workflow command and task reference on the first line; add instructions below it',
					)
				payload.text = prompt
			}
			let launch: PreparedLaunch
			if (read.task.workspaceId) {
				if (!read.task.projectId)
					throw new ProtocolError(
						-32004,
						'This task has incomplete project placement. Check its workspace before launching.',
					)
				launch = {
					route: 'project',
					launch: CreateSessionV2InputSchema.parse({ ...payload, workspaceId: read.task.workspaceId }),
				}
			} else {
				if (
					read.task.projectId ||
					hostId !== read.session.hostId ||
					!/^(\/|[A-Za-z]:[\\/])/.test(read.session.workingDirectory)
				)
					throw new ProtocolError(
						-32004,
						'Use the source host with its existing absolute directory. No directory is inferred from this editor.',
					)
				launch = {
					route: 'directory',
					launch: LaunchSessionInputSchema.parse({
						...payload,
						id: sessionId,
						workingDirectory: read.session.workingDirectory,
					}),
				}
			}
			if (generation !== expected) throw new ProtocolError(-32004, 'Reconnect and prepare this session again')
			prepared.set(sessionId, {
				taskId: read.task.id,
				sourceId: read.session.id,
				target: read.next.label,
				projectId: read.task.projectId,
				input: launch,
				state: 'prepared',
			})
			return {
				outcome: 'prepared',
				preparationId: sessionId,
				taskId: read.task.id,
				sessionId,
				firstPrompt: payload.text,
				route: launch.route,
				placement: launch.route === 'project' ? read.task.workspaceId : read.session.workingDirectory,
			}
		},
		async create(input: unknown) {
			const id = text(object(input).preparationId),
				entry = prepared.get(id),
				expected = generation
			if (!entry || entry.state !== 'prepared')
				throw new ProtocolError(-32004, 'Check the saved session identity before preparing another launch')
			entry.state = 'pending'
			try {
				const read = await inspect({ taskId: entry.taskId, sessionId: entry.sourceId })
				if (generation !== expected || read.next?.label !== entry.target)
					throw new ProtocolError(-32004, 'Refresh the workflow before launching')
				if (read.next.sessionId) {
					entry.state = 'created'
					return { outcome: 'created', taskId: entry.taskId, sessionId: read.next.sessionId }
				}
				const payload = entry.input.launch
				if (
					read.task.projectId !== entry.projectId ||
					payload.text.split('\n')[0] !== `${read.next.command} .humanlayer/tasks/${read.task.slug}`
				)
					throw new ProtocolError(-32004, 'The workflow or task placement changed. Refresh before launching.')
				if (!(await tasks.hosts()).some((host) => host.id === payload.hostId && host.online))
					throw new ProtocolError(-32004, 'Connect the selected host before launching')
				launchSettings(await tasks.models(text(payload.hostId)), { ...payload, agent: payload.codingAgent })
				if (generation !== expected) throw new ProtocolError(-32004, 'Reconnect and prepare this session again')
				if (
					entry.input.route === 'project'
						? entry.input.launch.workspaceId !== read.task.workspaceId
						: read.task.workspaceId ||
							entry.input.launch.workingDirectory !== read.session.workingDirectory ||
							payload.hostId !== read.session.hostId
				)
					throw new ProtocolError(-32004, 'Task placement changed. Refresh before launching.')
				const result =
					entry.input.route === 'project'
						? await source.create(entry.input.launch)
						: await source.launch(entry.input.launch)
				if (result !== id) throw new Error('Unexpected session identity')
				entry.state = 'created'
				return { outcome: 'created', taskId: entry.taskId, sessionId: result }
			} catch (error) {
				entry.state =
					error instanceof ProtocolError ||
					(error &&
						typeof error === 'object' &&
						'status' in error &&
						[400, 401, 402, 403, 404, 409, 422].includes(Number(error.status)))
						? 'rejected'
						: 'unknown'
				return { outcome: entry.state, taskId: entry.taskId, sessionId: id }
			}
		},
		async reconcile(input: unknown) {
			const params = object(input),
				taskId = text(params.taskId),
				sessionId = text(params.sessionId)
			const task = await source.task(taskId),
				sessions = task && (await source.sessions(taskId))
			return {
				outcome: sessions?.some((session) => session.id === sessionId && session.taskId === taskId)
					? 'created'
					: 'unconfirmed',
				taskId,
				sessionId,
			}
		},
		clear() {
			generation++
			prepared.clear()
		},
	}
}
