import { appendFileSync, existsSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'

import type { DiffComment } from '../../../../packages/db/src/tables/diff-comments.ts'
import { RPI_SKILLS } from '../../../../packages/ui/src/constants/rpi-skill-metadata.ts'
import type { FileRow, BodyRow } from '../../bridge/src/adapters/diff-streams.ts'
import { snapshotStore, type Snapshots } from '../../bridge/src/adapters/snapshots.ts'
import { createHandlers } from '../../bridge/src/handlers.ts'
import type { Entity } from '../../bridge/src/protocol.ts'
import type { ArtifactThread } from '../../bridge/src/services/artifacts.ts'
import { requestEntities, type RequestDetail } from '../../bridge/src/services/attention.ts'
import { projectHost } from '../../bridge/src/services/hosts.ts'
import type { QueueSnapshot } from '../../bridge/src/services/queue.ts'
import type { WorkflowSession, WorkflowTask } from '../../bridge/src/services/workflow.ts'
import { serve } from '../../bridge/src/transport.ts'
import { taskFixture, projectId } from '../bridge/task-fixture.ts'

const state = process.env.HUMANLAYER_TEST_STATE
if (!state) throw new Error('Test state directory is required')
const owner = join(state, 'child.pid')
if (existsSync(owner)) throw new Error('Two bridge children are running')
writeFileSync(owner, String(process.pid))
const record = (event: string) => appendFileSync(join(state, 'events'), `${event}\n`)
record(`start:${process.pid}`)
let active = false
const sessionFollowers = new Set<string>()
const recoveredStream = existsSync(join(state, 'stream-seen'))
const request = JSON.parse(await readFile(process.env.HUMANLAYER_TEST_REQUEST as string, 'utf8')) as RequestDetail
const pendingRequests = () =>
	[
		request,
		{ ...request, id: 'request-lost' },
		{ ...request, id: 'request-feedback', requestKind: 'tool' as const, questions: [] },
		...created
			.filter((row) => row.name === 'Orchestration acceptance')
			.map((row) => ({ ...request, id: 'orchestration-approval', taskId: row.taskId, sessionId: row.sessionId })),
	].filter((item) => !existsSync(join(state, item.id)))
let publishOverview: (() => void) | undefined
const createdPath = join(state, 'created-tasks.json')
const created: { taskId: string; sessionId: string; name: string; projectId: string | null; archived: boolean }[] =
	existsSync(createdPath) ? JSON.parse(readFileSync(createdPath, 'utf8')) : []
function acceptLaunch(taskId: string, sessionId: string, name: string, projectId: string | null) {
	record(`create:${taskId}:${sessionId}`)
	created.push({ taskId, sessionId, name, projectId, archived: false })
	writeFileSync(createdPath, JSON.stringify(created))
	if (name === 'Lose launch response') process.exit(0)
	publishOverview?.()
}
const tasks = taskFixture()
const workflowTasks: WorkflowTask[] = [false, true].map((project, index) => ({
	id: `019b0df1-0000-7000-8000-00000000005${index}`,
	slug: project ? 'project-workflow' : 'directory-workflow',
	workflowType: 'prd_tdd',
	worktreeTiming: 'never',
	projectId: project ? projectId : null,
	workspaceId: project ? projectId : null,
	archived: false,
}))
const workflowFile = join(state, 'workflow-sessions.json')
const workflowSessions: WorkflowSession[] = existsSync(workflowFile)
	? JSON.parse(readFileSync(workflowFile, 'utf8'))
	: workflowTasks.map((task, index) => ({
			id: `019b0df1-0000-7000-8000-00000000006${index}`,
			taskId: task.id,
			createdAt: 1,
			labels: ['rpi:research'],
			hostId: 'host-selected',
			workingDirectory: '/host/existing-task',
			archived: false,
		}))
function acceptWorkflow(
	input: { taskId?: string | null; text: string; hostId?: string; workingDirectory?: string },
	sessionId: string,
	route: string,
) {
	if (!input.taskId) throw new Error('Missing workflow task identity')
	record(`workflow-create:${route}:${sessionId}`)
	appendFileSync(join(state!, 'workflow-payloads.jsonl'), `${JSON.stringify({ route, input })}\n`)
	const skill = RPI_SKILLS.find((skill) => input.text.startsWith(`/${skill.name} `))
	workflowSessions.push({
		id: sessionId,
		taskId: input.taskId,
		labels: skill ? [skill.label.name] : [],
		hostId: input.hostId ?? 'host-selected',
		workingDirectory: input.workingDirectory ?? '/host/existing-task',
		createdAt: Date.now(),
		archived: false,
	})
	writeFileSync(workflowFile, JSON.stringify(workflowSessions))
	if (input.text.includes('Lose workflow response')) process.exit(0)
	publishOverview?.()
}
const diffFixture = JSON.parse(await readFile(process.env.HUMANLAYER_TEST_DIFF as string, 'utf8')) as {
	file: FileRow
	baseline: BodyRow
	version: BodyRow
}
const identity = {
	accountId: 'test-user',
	organizationId: 'test-org',
	environment: 'local',
	apiOrigin: 'http://localhost:8700',
	syncOrigin: 'http://localhost:8888',
}
const queueFile = join(state, 'queue.json')
const queueState: QueueSnapshot & {
	operations: Record<
		string,
		{ changes: 'committed'; delivery: { state: 'none' | 'pending' | 'failed'; reason?: string } }
	>
} = existsSync(queueFile)
	? JSON.parse(readFileSync(queueFile, 'utf8'))
	: {
			messages: [1, 2].map((index) => ({
				id: `00000000-0000-7000-8000-00000000000${index}`,
				content: 'Identical summary',
				baseline: `baseline-${index}`,
			})),
			operations: {},
		}
let snapshots: Snapshots
const artifactFile = join(state, 'artifact-comments.json')
const artifactRows: ArtifactThread[] = existsSync(artifactFile) ? JSON.parse(readFileSync(artifactFile, 'utf8')) : []
const persistArtifacts = () => writeFileSync(artifactFile, JSON.stringify(artifactRows))
const reviewFile = join(state, 'review-comments.json')
let reviewRows: DiffComment[] = existsSync(reviewFile) ? JSON.parse(readFileSync(reviewFile, 'utf8')) : []
const persistReview = () =>
	writeFileSync(
		reviewFile,
		JSON.stringify(reviewRows, (_key, value) => (typeof value === 'bigint' ? String(value) : value)),
	)
tasks.create = async (input) => {
	acceptLaunch(input.taskId, input.firstSession.id as string, input.name, input.projectId)
	return {
		taskId: input.taskId,
		sessionId: input.firstSession.id as string,
		result: input.name === 'Existing launch' ? 'already-exists' : 'created',
	}
}
tasks.launchDraft = async (input) => {
	acceptLaunch(input.draftId, input.firstSession.id, input.name, null)
	return { taskId: input.draftId, firstSessionId: input.firstSession.id, outcome: 'created' }
}
tasks.task = async (id) => {
	const found = created.find((item) => item.taskId === id)
	return found && { id, name: found.name, owner: 'test-user', archived: found.archived }
}
tasks.session = async (id) => {
	if (id === 's1') return { id, taskId: 't1', creator: 'test-user', status: 'running', archived: false }
	const found = created.find((item) => item.sessionId === id)
	return found && { id, taskId: found.taskId, creator: 'test-user', status: 'running', archived: false }
}
tasks.interrupt = async (input) => {
	assertStopPayload(input)
	record(`stop:${input.sessionId}`)
	return { success: true }
}
function assertStopPayload(input: { sessionId: string }) {
	if (Object.keys(input).join(',') !== 'sessionId') throw new Error('Stop carried an unexpected payload')
}
const registry = createHandlers(
	{
		workflow: {
			task: async (id) => workflowTasks.find((task) => task.id === id),
			sessions: async (id) => workflowSessions.filter((session) => session.taskId === id),
			launch: async (input) => {
				acceptWorkflow(input, input.id!, 'directory')
				return input.id!
			},
			create: async (input) => {
				acceptWorkflow(input, input.sessionId!, 'project')
				return input.sessionId!
			},
		},
		orchestratorPrompt: __PROJECT_ORCHESTRATOR_PROMPT__,
		orchestrator: {
			project: async (id) => ({ id, name: 'Project', archived: false }),
			session: async (id) => {
				const row = created.find((row) => row.sessionId === id)
				return row && { id, taskId: row.taskId, archived: row.archived }
			},
			task: async (id) => {
				const row = created.find((row) => row.taskId === id)
				return row && { id, projectId: row.projectId, archived: row.archived }
			},
			recipients: async (taskId) =>
				created
					.filter((row) => row.taskId === taskId)
					.map((row) => ({
						id: row.sessionId,
						taskId,
						name: row.name,
						status: 'running',
						eligible: !row.archived,
						activity: 1,
					})),
		},
		initialize: async (input) => {
			const current = {
				...identity,
				accountId: existsSync(join(state, 'other-account')) ? 'other-user' : identity.accountId,
			}
			snapshots = await snapshotStore(state, current, (input as { instanceId: string }).instanceId)
			return current
		},
		snapshots: () => snapshots,
		search: {
			authorize: async () => {},
			sessionTask: async () => ({ taskId: 't1' }),
			saved: async () => ({ hits: [], persistedIds: [], coverage: 'complete', nextCursor: null, scanned: 0 }),
			async *captures(query) {
				record(`search:${query.scope}:${query.source}`)
				const content = '# Plan\nCaptured text\nFinal line'
				const taskId = query.taskId ?? workflowTasks[0]!.id
				const capture = await snapshots.captureArtifact(
					{ taskId, artifactId: 'artifact-text', fileName: 'plan.md' },
					content,
				)
				yield { kind: 'artifact', taskId, captureId: capture.handle, label: 'plan.md', content }
				yield { unavailable: 'Visual artifact has no searchable text' }
			},
		},
		artifacts: {
			list: async (taskId) => [
				{ id: 'artifact-text', taskId, fileName: 'plan.md', contentType: 'text/markdown' },
				{ id: 'artifact-visual', taskId, fileName: 'visual; not-a-command.html', contentType: 'text/html' },
			],
			content: async (_artifact, version) => {
				record('artifact-content')
				return version ? '# Old plan\nArchived context' : '# Plan\nCaptured text\nFinal line'
			},
			versions: async () => ({ archived: [{ id: 'archived-artifact', label: 'Version 1' }] }),
			external: async () => {
				record('artifact-external')
				return 'https://viewer.example/artifacts/visual?signature=temporary-secret'
			},
		},
		artifactComments: {
			list: async () => artifactRows,
			create: async (input) => {
				record(`artifact-create:${input.replyToCommentId ? 'reply' : 'root'}`)
				artifactRows.push({
					id: input.id,
					artifactId: input.artifactId,
					fileName: 'plan.md',
					rootId: input.replyToCommentId ?? null,
					text: input.contentText,
					quote: input.commentedUponBlockText ?? null,
					previous: input.previousBlockText ?? null,
					next: input.nextBlockText ?? null,
					resolved: false,
					deleted: false,
					author: 'Reviewer',
				})
				persistArtifacts()
				if (input.contentText === 'artifact-lost-save') process.exit(0)
			},
			resolve: async (input) => {
				record(`artifact-resolve:${input.isResolved}`)
				const row = artifactRows.find((row) => row.id === input.commentId)
				if (row) row.resolved = input.isResolved
				persistArtifacts()
			},
		},
		reviews: {
			list: async (taskId) => reviewRows.filter((row) => row.task_id === taskId),
			create: async (input) => {
				record(`review-create:${input.id}`)
				reviewRows.push({
					id: input.id,
					task_id: input.taskId,
					organization_id: 'test-org',
					resource_owner_user_id: 'test-user',
					created_by_user_id: 'test-user',
					reply_to_comment_id: null,
					created_at: 1n,
					updated_at: 1n,
					content_text: input.contentText,
					content_json: null,
					anchor_json: input.anchor,
					is_resolved: false,
					resolved_by_user_id: null,
					is_deleted: false,
					created_by_agent: false,
				})
				persistReview()
				if (input.contentText === 'lose-save-response') process.exit(0)
			},
			reply: async (input) => {
				record('review-reply')
				const root = reviewRows.find((row) => row.id === input.rootCommentId)
				if (!root) throw new Error('Missing root')
				reviewRows.push({
					...root,
					id: input.id,
					reply_to_comment_id: input.rootCommentId,
					anchor_json: null,
					content_text: input.contentText,
				})
				persistReview()
			},
			resolve: async (input) => {
				record(`review-resolve:${input.isResolved}`)
				reviewRows = reviewRows.map((row) =>
					row.id === input.commentId ? { ...row, is_resolved: input.isResolved } : row,
				)
				persistReview()
			},
			recipients: async (taskId) => [
				{
					id: created.find((row) => row.taskId === taskId)?.sessionId ?? 'session-1',
					taskId,
					name: 'Review recipient',
					status: 'running',
					activity: 10,
					eligible: true,
				},
			],
			send: async (input) => {
				record(
					`${input.text.includes('Artifact feedback') ? 'artifact-send' : 'review-send'}:${input.sessionId}`,
				)
				if (input.text.includes('lose-delivery-response')) process.exit(0)
				return { kind: 'queued' }
			},
		},
		diffs: {
			async follow(_taskId, bodies, signal, publish) {
				record(`diff-open:${bodies ? 'bodies' : 'files'}`)
				signal.addEventListener('abort', () => record(`diff-close:${bodies ? 'bodies' : 'files'}`), {
					once: true,
				})
				publish('versions', bodies ? [diffFixture.baseline, diffFixture.version] : [diffFixture.file])
			},
		},
		tasks,
		source: {
			async follow(signal, publish) {
				if (active) throw new Error('Two overview followers are running')
				active = true
				record('subscribe')
				signal.addEventListener(
					'abort',
					() => {
						active = false
						record('close')
					},
					{ once: true },
				)
				const fixture = JSON.parse(await readFile(process.env.HUMANLAYER_TEST_FIXTURE as string, 'utf8')) as {
					entities: Entity[]
				}
				publishOverview = () => {
					if (!signal.aborted)
						publish([
							...fixture.entities,
							{ kind: 'project', id: projectId, name: 'Orchestration project' },
							...(process.env.HUMANLAYER_TEST_SUITE?.startsWith('launch') ||
							process.env.HUMANLAYER_TEST_SUITE?.startsWith('journey')
								? [
										...workflowTasks.map(
											(task): Entity => ({
												kind: 'task',
												id: task.id,
												name: task.slug!,
												projectId: task.projectId,
											}),
										),
										...workflowSessions.map(
											(session): Entity => ({
												kind: 'session',
												id: session.id,
												taskId: session.taskId,
												name: session.labels.join(', '),
												hostId: session.hostId,
												status: 'Done',
											}),
										),
									]
								: []),
							...requestEntities(pendingRequests()),
							projectHost({ host_id: 'host-selected', host_name: 'Chosen host', status: 'online' }),
							...created
								.filter((item) => !item.archived)
								.flatMap((item): Entity[] => [
									{ kind: 'task', id: item.taskId, name: item.name, projectId: item.projectId },
									{
										kind: 'session',
										id: item.sessionId,
										taskId: item.taskId,
										name: item.name,
										status: 'Running',
										hostId: 'host-selected',
									},
								]),
						])
				}
				publishOverview()
			},
		},
		sessions: {
			async live(id, signal, receive, ready) {
				ready()
				if (id === 's1' && !recoveredStream) {
					const base = {
						session_id: id,
						message_seq: 4,
						timestamp: 4,
						block_seq: 0,
						conversation_event_id: 'smoke-partial',
					}
					receive({ ...base, id: 'start-partial', type: 'text_block_start' })
					receive({ ...base, id: 'delta-0', type: 'text_delta', delta_seq: 0, content: 'streamed ' })
					await delay(75, undefined, { signal })
					receive({ ...base, id: 'delta-1', type: 'text_delta', delta_seq: 1, content: 'partial' })
					writeFileSync(join(state, 'stream-seen'), 'seen')
				}
				await new Promise<void>((resolve) => {
					if (signal.aborted) resolve()
					else signal.addEventListener('abort', () => resolve(), { once: true })
				})
			},
			async follow(id, signal, publish) {
				if (sessionFollowers.has(id)) throw new Error('Duplicate session follower')
				sessionFollowers.add(id)
				record(`session-open:${id}`)
				signal.addEventListener(
					'abort',
					() => {
						sessionFollowers.delete(id)
						record(`session-close:${id}`)
					},
					{ once: true },
				)
				publish([
					...(id === 's1' && recoveredStream
						? [
								{
									id: 'smoke-partial',
									event_type: 'message',
									role: 'assistant',
									content: 'Recovered streamed response',
									created_at: 4,
								},
							]
						: []),
					{
						id: 'message',
						event_type: 'message',
						role: 'assistant',
						content: 'Live conversation',
						created_at: 1,
					},
					{
						id: 'tool',
						event_type: 'tool_call',
						tool_name: 'Read',
						tool_call_id: 'call',
						tool_input_json: { path: 'test.lua' },
						created_at: 2,
					},
					{
						id: 'result',
						event_type: 'tool_result',
						tool_result_for_id: 'call',
						tool_result_content:
							id === 's1' ? 'captured output\n' + '\u00e9'.repeat(600000) : 'captured output',
						created_at: 3,
					},
				])
				await new Promise<void>((resolve) => {
					if (signal.aborted) resolve()
					else signal.addEventListener('abort', () => resolve(), { once: true })
				})
			},
			async send(input) {
				record(`send:${input.intent}:${input.text}`)
				if (input.text === 'lose-response') process.exit(0)
				return { kind: input.intent === 'send' ? 'queued' : 'continued' }
			},
		},
		requests: {
			get: (id) => pendingRequests().find((item) => item.id === id),
			async resolve(request, response) {
				record(`respond:${request.id}:${response.action}`)
				appendFileSync(
					join(state, 'request-payloads.jsonl'),
					`${JSON.stringify({ id: request.id, response })}\n`,
				)
				writeFileSync(join(state, request.id), 'resolved')
				if (request.id === 'request-lost') process.exit(0)
				publishOverview?.()
				return 'resolved'
			},
		},
		queue: {
			read: async () => {
				record('queue-read')
				return { messages: queueState.messages }
			},
			write: async (input) => {
				record(`queue-write:${input.operationId}`)
				appendFileSync(join(state, 'queue-payloads.jsonl'), `${JSON.stringify(input)}\n`)
				const prior = queueState.operations[input.operationId]
				if (prior) return { kind: 'accepted', result: prior }
				for (const change of input.changes) {
					const message = queueState.messages.find((message) => message.id === change.id)
					if (change.type !== 'create' && (!message || message.baseline !== change.expected))
						return { kind: 'rejected', reason: 'The message changed.' }
				}
				for (const change of input.changes) {
					if (change.type === 'delete')
						queueState.messages = queueState.messages.filter((message) => message.id !== change.id)
					else if (change.type === 'create')
						queueState.messages.push({
							id: change.id,
							content: change.content,
							baseline: change.content,
						})
					else {
						const message = queueState.messages.find((message) => message.id === change.id)
						if (message) {
							if (message.content !== change.content) message.baseline = change.content
							message.content = change.content
						}
					}
				}
				if (input.order)
					queueState.messages.sort(
						(a, b) => input.order!.desiredIds.indexOf(a.id) - input.order!.desiredIds.indexOf(b.id),
					)
				const result = {
					changes: 'committed' as const,
					delivery: { state: input.delivery.type === 'interrupt' ? ('pending' as const) : ('none' as const) },
				}
				queueState.operations[input.operationId] = result
				writeFileSync(queueFile, JSON.stringify(queueState))
				if (
					input.changes.some((change) => change.type !== 'delete' && change.content === 'Queue response loss')
				)
					process.exit(0)
				return { kind: 'accepted', result }
			},
			operation: async (input) => {
				record(`queue-lookup:${input.operationId}`)
				const operation = queueState.operations[input.operationId]
				if (operation?.delivery.state === 'pending') {
					operation.delivery = {
						state: 'failed',
						reason: 'The session stopped before delivery. Your queue changes remain saved.',
					}
					writeFileSync(queueFile, JSON.stringify(queueState))
				}
				return { result: queueState.operations[input.operationId] ?? null }
			},
		},
	},
	(method, params) => server.notify(method, params),
)
const server = serve(process.stdin, process.stdout, registry.handlers, registry.close)
function close() {
	server.stop()
	if (existsSync(owner)) unlinkSync(owner)
	record(`exit:${process.pid}`)
}
process.on('exit', close)
process.on('SIGTERM', () => process.exit(0))
process.on('SIGINT', () => process.exit(0))
