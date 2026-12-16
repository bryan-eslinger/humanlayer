import { LaunchTaskDraftInputSchema } from '@humanlayer/riptide-api-contract/api/tasks/launch-draft'
import { CreateTaskV2InputSchema } from '@humanlayer/riptide-api-contract/api/tasks/v2/create'
import type { RiptideApiInputs, RiptideApiOutputs } from '@humanlayer/riptide-api-contract/contract-router'
import { uuidv7 } from 'uuidv7'

import { object, ProtocolError, text } from '../protocol.ts'
import type { Host } from './hosts.ts'
import { launchSettings, type LaunchModel } from './launch-settings.ts'

type Inputs = RiptideApiInputs['tasks']
type Project = RiptideApiOutputs['projects']['v2']['get']
type Sources = RiptideApiOutputs['projects']['v2']['repositorySources']['get']['sources']
export interface TaskRecord {
	id: string
	name: string
	archived: boolean
	owner: string
}
export interface SessionRecord {
	id: string
	taskId: string | null
	creator: string
	status: string
	archived: boolean
}
export interface TaskSource {
	models(hostId: string): Promise<LaunchModel[]>
	hosts(): Promise<Host[]>
	project(projectId: string, hostId: string): Promise<Project>
	sources(projectId: string, hostId: string): Promise<Sources>
	create(
		input: Inputs['v2']['create'],
	): Promise<{ taskId: string; sessionId: string; result: 'created' | 'already-exists' }>
	launchDraft(
		input: Inputs['launchDraft'],
	): Promise<{ taskId: string; firstSessionId: string; outcome: 'created' | 'promoted' | 'already-launched' }>
	task(id: string): Promise<TaskRecord | undefined>
	session(id: string): Promise<SessionRecord | undefined>
	archived(): Promise<TaskRecord[]>
	managementSessions?(taskId: string): Promise<(SessionRecord & { name: string })[]>
	rename(input: { taskId: string; name: string }): Promise<{ success: boolean }>
	archive(input: { taskId: string; archived: boolean; cascadeToSessions: boolean }): Promise<{ success: boolean }>
	interrupt(input: { sessionId: string }): Promise<{ success: boolean }>
}

export const presets = [
	{ id: 'freeform', label: 'Freeform', workflowType: 'freeform', auto: false },
	{ id: 'rpi', label: 'RPI / Medium', workflowType: 'outline_only', auto: true },
	{ id: 'prd-tdd', label: 'PRD / TDD / Large', workflowType: 'prd_tdd', auto: true },
	{ id: 'small', label: 'Small', workflowType: 'freeform', auto: true },
	{ id: 'exploratory', label: 'Exploratory', workflowType: 'oneshot', auto: false },
] as const

type Launch =
	| { path: 'project'; payload: Inputs['v2']['create'] }
	| { path: 'directory'; payload: Inputs['launchDraft'] }
type Placement =
	| { directory: string; workspace: string }
	| {
			project: string
			defaultRepository: string
			repositories: { identity: string; source: Sources[string] | undefined; setupCommand: string | null }[]
	  }
type Preparation = {
	taskId: string
	sessionId: string
	launch: Launch
	recipe?: string
	state: 'prepared' | 'pending' | 'unknown' | 'created' | 'rejected'
}

export function createTasks(source: TaskSource, account: () => string) {
	const preparations = new Map<string, Preparation>()
	let generation = 0
	function checkGeneration(expected: number) {
		if (expected !== generation)
			throw new ProtocolError(-32004, 'Reconnect and prepare this launch again before creating a task')
	}
	async function host(id: string) {
		const found = (await source.hosts()).find((item) => item.id === id)
		if (!found?.online) throw new ProtocolError(-32004, 'Connect the selected host before creating a task')
		return found
	}
	async function recipe(projectId: string, hostId: string) {
		const [read, sources] = await Promise.all([
			source.project(projectId, hostId),
			source.sources(projectId, hostId),
		])
		if (read.project.id !== projectId || read.project.archived || !read.project.repositories.length)
			throw new ProtocolError(-32004, 'Choose an active project with repositories before creating a task')
		const missing = read.project.repositories.filter((repository) => {
			const selected = sources[repository.repositoryIdentity]
			return !selected || selected.kind === 'unknown' || (selected.kind === 'filesystem' && !selected.path.trim())
		})
		if (missing.length)
			throw new ProtocolError(
				-32004,
				`Configure repository sources on the selected host in HumanLayer before launching: ${missing.map((item) => item.repositoryIdentity).join(', ')}`,
			)
		return { ...read, sources }
	}
	async function owned(id: string) {
		const task = await source.task(id)
		if (!task || task.owner !== account())
			throw new ProtocolError(-32004, 'Choose a task you own to manage it here')
		return task
	}
	async function mutation(run: () => Promise<{ success: boolean }>) {
		try {
			return { outcome: (await run()).success ? 'applied' : 'rejected' }
		} catch (error) {
			return { outcome: rejected(error) ? 'rejected' : 'unknown' }
		}
	}
	return {
		async archiveImpact(input: unknown) {
			const expected = generation
			const task = await owned(text(object(input).taskId))
			if (!source.managementSessions)
				throw new ProtocolError(-32004, 'Could not inspect affected sessions. Install matching bridge files.')
			const sessions = (await source.managementSessions(task.id)).filter((row) => row.taskId === task.id)
			checkGeneration(expected)
			return {
				taskId: task.id,
				sessions: sessions.map(({ id, name, status, archived }) => ({ id, name, status, archived })),
			}
		},
		async options(input: unknown) {
			const params = object(input),
				hostId = text(params.hostId)
			await host(hostId)
			const models = await source.models(hostId)
			if (typeof params.projectId !== 'string') return { presets, models, repositories: [] }
			const read = await recipe(params.projectId, hostId)
			return {
				presets,
				models,
				repositories: read.project.repositories.map((item) => ({
					identity: item.repositoryIdentity,
					default: item.default,
					source: read.sources[item.repositoryIdentity],
					setupCommand: item.setupCommand ?? null,
				})),
			}
		},
		async prepare(input: unknown) {
			const expected = generation
			const params = object(input),
				hostId = text(params.hostId),
				name = text(params.name).trim(),
				prompt = text(params.prompt)
			if (!name || !prompt.trim())
				throw new ProtocolError(-32602, 'Enter a task name and prompt before creating a task')
			const selected = presets.find((item) => item.id === params.preset)
			if (!selected) throw new ProtocolError(-32602, 'Choose an existing workflow or freeform')
			const selectedHost = await host(hostId)
			const settings = launchSettings(await source.models(hostId), params)
			const taskId = uuidv7(),
				sessionId = uuidv7(),
				eventId = uuidv7()
			const slug = `${
				name
					.toLowerCase()
					.replace(/[^a-z0-9]+/g, '-')
					.replace(/^-|-$/g, '')
					.slice(0, 50) || 'task'
			}-${taskId.slice(-12)}`
			const guided = selected.workflowType === 'outline_only' || selected.workflowType === 'prd_tdd'
			let content = prompt
			if (selected.id === 'small')
				content +=
					'\n\nWhen the change is done and you are confident in it, end your final answer with this section, copied exactly, code block included:\n\n### Next steps\n\nTo create a PR, use the button below, or create a new session with the following command:\n\n```\n/rpi:describe-pr\n```'
			let sessionText = content,
				title = name,
				permissionsMode = params.permissionsMode
			if (guided) {
				sessionText = `use the rpi:create-research-questions skill for .humanlayer/tasks/${slug}`
				title = `research-questions: Research questions for ${slug}`
				permissionsMode = 'bypass'
			}
			if (selected.workflowType === 'oneshot') {
				sessionText = `use the rpi:implement-plan skill (no subagent) for .humanlayer/tasks/${slug}; there's no plan, just implement the ticket.md, and then read the final answer template reference from the implement plan skill's directory, and reproduce the final answer from that reference exactly as indicated.`
				title = `implement-plan: Implement ${slug}`
				permissionsMode = 'bypass'
			}
			const firstSession = {
				id: sessionId,
				eventId,
				hostId,
				title,
				text: sessionText,
				...settings,
				permissionsMode,
				intent: selected.id === 'small' ? 'implementation' : undefined,
			}
			const flags = {
				autoAdvanceQuestionsToResearch: selected.auto && guided,
				autoAdvanceResearchToDesign: selected.auto && guided,
				autoAdvancePlanToWorktree: false,
				autoAdvanceWorktreeToImplementation: selected.auto && guided,
				autoAdvanceImplementationToPr: selected.id === 'small',
			}
			const common = {
				name,
				slug,
				taskContent: content,
				ticketDescription: prompt,
				workflowType: selected.workflowType,
				...flags,
			}
			let launch: Launch
			let recipeRevision: string | undefined
			let placement: Placement
			if (typeof params.projectId === 'string') {
				const read = await recipe(params.projectId, hostId)
				recipeRevision = JSON.stringify({ repositories: read.project.repositories, sources: read.sources })
				const defaultId = text(params.repositoryIdentity)
				if (!read.project.repositories.some((item) => item.repositoryIdentity === defaultId))
					throw new ProtocolError(-32602, 'Choose a repository from the selected project')
				const repositories = read.project.repositories.map((item) => ({
					...item,
					branch: slug,
					default: item.repositoryIdentity === defaultId,
				}))
				const parsed = CreateTaskV2InputSchema.safeParse({
					...common,
					taskId,
					workspaceId: taskId,
					sessionId,
					eventId,
					projectId: params.projectId,
					repositories,
					defaultRepositoryIdentity: defaultId,
					firstSession,
				})
				if (!parsed.success)
					throw new ProtocolError(
						-32602,
						'Could not prepare the task. Check the agent, model, permissions, and project configuration.',
					)
				launch = { path: 'project', payload: parsed.data }
				placement = {
					project: read.project.name,
					defaultRepository: defaultId,
					repositories: repositories.map((item) => ({
						identity: item.repositoryIdentity,
						source: read.sources[item.repositoryIdentity],
						setupCommand: item.setupCommand ?? null,
					})),
				}
			} else {
				const directory = text(params.directory).trim()
				if (!directory.startsWith('/') && !/^[A-Za-z]:[\\/]/.test(directory))
					throw new ProtocolError(
						-32602,
						'Enter an absolute directory on the selected host. No directory is inferred from this editor.',
					)
				const parsed = LaunchTaskDraftInputSchema.safeParse({
					...common,
					draftId: taskId,
					defaultWorkingDirectory: directory,
					worktreeTiming: 'later',
					firstSession: { ...firstSession, workingDirectory: directory },
				})
				if (!parsed.success)
					throw new ProtocolError(
						-32602,
						'Could not prepare the task. Check the agent, model, permissions, and directory.',
					)
				launch = { path: 'directory', payload: parsed.data }
				placement = { directory, workspace: 'Uses the existing host directory; workspace setup is deferred' }
			}
			checkGeneration(expected)
			preparations.set(taskId, { taskId, sessionId, launch, recipe: recipeRevision, state: 'prepared' })
			return {
				preparationId: taskId,
				taskId,
				sessionId,
				hostId,
				host: selectedHost.name,
				name,
				preset: selected.label,
				agent: launch.payload.firstSession.codingAgent,
				provider: launch.payload.firstSession.provider,
				model: launch.payload.firstSession.model,
				effort: launch.payload.firstSession.effort,
				permissionsMode: launch.payload.firstSession.permissionsMode,
				prompt,
				firstPrompt: sessionText,
				placement,
			}
		},
		async create(input: unknown) {
			const expected = generation
			const prepared = preparations.get(text(object(input).preparationId))
			if (!prepared || prepared.state !== 'prepared')
				throw new ProtocolError(
					-32004,
					'This launch cannot be sent again. Check the task list or reconcile its saved identity.',
				)
			prepared.state = 'pending'
			try {
				await host(prepared.launch.payload.firstSession.hostId)
				const first = prepared.launch.payload.firstSession
				launchSettings(await source.models(first.hostId), { ...first, agent: first.codingAgent })
				if (prepared.launch.path === 'project') {
					const current = await recipe(
						prepared.launch.payload.projectId,
						prepared.launch.payload.firstSession.hostId,
					)
					if (
						prepared.recipe !==
						JSON.stringify({ repositories: current.project.repositories, sources: current.sources })
					) {
						prepared.state = 'rejected'
						return { outcome: 'rejected', taskId: prepared.taskId, sessionId: prepared.sessionId }
					}
				}
				checkGeneration(expected)
				const result =
					prepared.launch.path === 'project'
						? await source.create(prepared.launch.payload)
						: await source.launchDraft(prepared.launch.payload)
				const returnedSession = 'sessionId' in result ? result.sessionId : result.firstSessionId
				if (result.taskId !== prepared.taskId || returnedSession !== prepared.sessionId)
					throw new Error('Unexpected launch identity')
				prepared.state = 'created'
				return { outcome: 'created', taskId: result.taskId, sessionId: returnedSession }
			} catch (error) {
				prepared.state = rejected(error) ? 'rejected' : 'unknown'
				return { outcome: prepared.state, taskId: prepared.taskId, sessionId: prepared.sessionId }
			}
		},
		async reconcile(input: unknown) {
			const params = object(input),
				taskId = text(params.taskId),
				sessionId = text(params.sessionId)
			const [task, session] = await Promise.all([source.task(taskId), source.session(sessionId)])
			return {
				outcome: task?.owner === account() && session?.taskId === taskId ? 'created' : 'unconfirmed',
				taskId,
				sessionId,
			}
		},
		async archived() {
			return (await source.archived())
				.filter((item) => item.owner === account() && item.archived)
				.map(({ id, name }) => ({ id, name }))
		},
		async rename(input: unknown) {
			const expected = generation
			const params = object(input),
				task = await owned(text(params.taskId)),
				name = text(params.name).trim()
			if (!name) throw new ProtocolError(-32602, 'Enter a task name')
			checkGeneration(expected)
			return mutation(() => source.rename({ taskId: task.id, name }))
		},
		async archive(input: unknown) {
			const expected = generation
			const params = object(input),
				task = await owned(text(params.taskId))
			if (
				typeof params.archived !== 'boolean' ||
				typeof params.cascadeToSessions !== 'boolean' ||
				params.confirmed !== true
			)
				throw new ProtocolError(
					-32602,
					'Confirm the archive consequences and choose whether to include sessions',
				)
			checkGeneration(expected)
			return {
				...(await mutation(() =>
					source.archive({
						taskId: task.id,
						archived: params.archived as boolean,
						cascadeToSessions: params.cascadeToSessions as boolean,
					}),
				)),
				invalidateDiff: params.archived,
				taskId: task.id,
			}
		},
		async interrupt(input: unknown) {
			const expected = generation
			const params = object(input),
				session = await source.session(text(params.sessionId))
			if (
				!session ||
				session.creator !== account() ||
				session.archived ||
				!['running', 'needs_approval', 'launching', 'resuming'].includes(session.status) ||
				params.confirmed !== true
			)
				throw new ProtocolError(-32004, 'Choose your active session and explicitly confirm interruption')
			checkGeneration(expected)
			return mutation(() => source.interrupt({ sessionId: session.id }))
		},
		clear() {
			generation++
			preparations.clear()
		},
	}
}

function rejected(error: unknown) {
	if (error instanceof ProtocolError) return error.code !== -32000
	if (!error || typeof error !== 'object' || !('status' in error)) return false
	return [400, 401, 402, 403, 404, 409, 422].includes(Number(error.status))
}
