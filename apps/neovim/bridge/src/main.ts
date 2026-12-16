import { approvalSource } from './adapters/approvals.ts'
import { artifactCommentSource } from './adapters/artifact-comments.ts'
import { artifactSource } from './adapters/artifacts.ts'
import { createAuth, cliAuthDeps } from './adapters/auth.ts'
import { configFrom } from './adapters/config.ts'
import { reviewSource } from './adapters/diff-comments.ts'
import { diffSource } from './adapters/diff-streams.ts'
import { hostSource } from './adapters/hosts.ts'
import { orchestratorSource } from './adapters/orchestrator.ts'
import { overviewSource } from './adapters/overview.ts'
import { queueSource } from './adapters/queue.ts'
import { searchSource } from './adapters/search.ts'
import { sessionSource } from './adapters/sessions.ts'
import { snapshotStore, type Snapshots } from './adapters/snapshots.ts'
import { taskSource } from './adapters/tasks.ts'
import { workflowSource } from './adapters/workflow.ts'
import { createHandlers } from './handlers.ts'
import { object, text } from './protocol.ts'
import type { ArtifactSource, ArtifactCommentSource } from './services/artifacts.ts'
import type { RequestDetail } from './services/attention.ts'
import type { DiffSource } from './services/diffs.ts'
import type { OrchestratorSource } from './services/orchestrator.ts'
import type { OverviewSource } from './services/overview.ts'
import type { QueueSource } from './services/queue.ts'
import type { RequestSource } from './services/requests.ts'
import type { ReviewSource } from './services/reviews.ts'
import type { SearchSource } from './services/search.ts'
import type { SessionSource } from './services/sessions.ts'
import type { TaskSource } from './services/tasks.ts'
import type { WorkflowSource } from './services/workflow.ts'
import { serve } from './transport.ts'

let source: OverviewSource | undefined
let sessions: SessionSource | undefined
let requests: RequestSource | undefined
let tasks: TaskSource
let workflow: WorkflowSource
let queue: QueueSource
let diffs: DiffSource
let snapshots: Snapshots
let reviews: ReviewSource
let artifacts: ArtifactSource
let artifactComments: ArtifactCommentSource
let orchestrator: OrchestratorSource
let attention: RequestDetail[] = []
let search: SearchSource
const registry = createHandlers(
	{
		async initialize(input) {
			const config = configFrom(input)
			const auth = createAuth(config, await cliAuthDeps())
			const identity = await auth.initialize()
			const local = object(input)
			snapshots = await snapshotStore(text(local.stateRoot), identity, text(local.instanceId))
			diffs = diffSource(config, auth.token, identity.organizationId)
			attention = []
			source = overviewSource(
				config,
				auth.token,
				identity.accountId,
				(next) => {
					attention = next
				},
				hostSource(config, auth.token, identity.accountId),
			)
			tasks = taskSource(config, auth.token, identity.accountId)
			workflow = workflowSource(config, auth.token)
			sessions = sessionSource(config, auth.token)
			queue = queueSource(config, auth.token)
			reviews = reviewSource(config, auth.token, identity.accountId)
			artifacts = artifactSource(config, auth.token)
			artifactComments = artifactCommentSource(config, auth.token)
			search = searchSource(config, auth.token, artifacts, diffs, () => snapshots)
			orchestrator = orchestratorSource(config, auth.token, identity.accountId)
			requests = approvalSource(config, auth.token, (id) => attention.find((request) => request.id === id))
			return identity
		},
		source: {
			follow: (signal, publish) => {
				if (!source) throw new Error('Not initialized')
				return source.follow(signal, publish)
			},
		},
		sessions: {
			live: (...args) => {
				if (!sessions?.live) throw new Error('Not initialized')
				return sessions.live(...args)
			},
			follow: (...args) => {
				if (!sessions) throw new Error('Not initialized')
				return sessions.follow(...args)
			},
			send: (...args) => {
				if (!sessions) throw new Error('Not initialized')
				return sessions.send(...args)
			},
		},
		queue: {
			read: (...args) => queue.read(...args),
			write: (input) => queue.write(input),
			operation: (input) => queue.operation(input),
		},
		search: {
			saved: (...args) => search.saved(...args),
			captures: (...args) => search.captures(...args),
			authorize: (...args) => search.authorize(...args),
			sessionTask: (...args) => search.sessionTask(...args),
		},
		requests: {
			get: (id) => requests?.get(id),
			resolve: (...args) => {
				if (!requests) throw new Error('Not initialized')
				return requests.resolve(...args)
			},
		},
		tasks: {
			models: (hostId) => tasks.models(hostId),
			hosts: () => tasks.hosts(),
			project: (...args) => tasks.project(...args),
			sources: (...args) => tasks.sources(...args),
			create: (input) => tasks.create(input),
			launchDraft: (input) => tasks.launchDraft(input),
			task: (id) => tasks.task(id),
			session: (id) => tasks.session(id),
			archived: () => tasks.archived(),
			managementSessions: (id) => {
				if (!tasks.managementSessions) throw new Error('Not initialized')
				return tasks.managementSessions(id)
			},
			rename: (input) => tasks.rename(input),
			archive: (input) => tasks.archive(input),
			interrupt: (input) => tasks.interrupt(input),
		},
		workflow: {
			task: (id) => workflow.task(id),
			sessions: (id) => workflow.sessions(id),
			launch: (input) => workflow.launch(input),
			create: (input) => workflow.create(input),
		},
		diffs: {
			follow: async (taskId, bodies, signal, publish) => {
				await search.authorize(taskId, signal)
				return diffs.follow(taskId, bodies, signal, publish)
			},
		},
		snapshots: () => snapshots,
		orchestratorPrompt: __PROJECT_ORCHESTRATOR_PROMPT__,
		orchestrator: {
			project: (id) => orchestrator.project(id),
			session: (id) => orchestrator.session(id),
			task: (id) => orchestrator.task(id),
			recipients: (id) => orchestrator.recipients(id),
		},
		artifacts: {
			list: async (taskId, signal) => {
				await search.authorize(taskId, signal ?? AbortSignal.timeout(18_000))
				return artifacts.list(taskId, signal)
			},
			content: (...args) => artifacts.content(...args),
			external: (...args) => artifacts.external(...args),
			versions: (...args) => artifacts.versions(...args),
		},
		artifactComments: {
			list: (...args) => artifactComments.list(...args),
			create: (input) => artifactComments.create(input),
			resolve: (input) => artifactComments.resolve(input),
		},
		reviews: {
			list: (...args) => reviews.list(...args),
			create: (input) => reviews.create(input),
			reply: (input) => reviews.reply(input),
			resolve: (input) => reviews.resolve(input),
			recipients: (id) => reviews.recipients(id),
			send: (input) => reviews.send(input),
		},
	},
	(method, params) => server.notify(method, params),
)
const server = serve(process.stdin, process.stdout, registry.handlers, registry.close)
for (const signal of ['SIGTERM', 'SIGINT'] as const) {
	process.on(signal, () => {
		server.stop()
		process.exit(0)
	})
}
