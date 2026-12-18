import type { Snapshots } from './adapters/snapshots.ts'
import { PROTOCOL_VERSION, VERSION, ProtocolError, object, type Identity, type OverviewEvent } from './protocol.ts'
import { createArtifacts, type ArtifactSource, type ArtifactCommentSource } from './services/artifacts.ts'
import { createDiffs, type DiffSource } from './services/diffs.ts'
import { createOrchestrator, type OrchestratorSource } from './services/orchestrator.ts'
import { createOverview, type OverviewSource } from './services/overview.ts'
import { createQueue, type QueueSource } from './services/queue.ts'
import { createRequests, type RequestSource } from './services/requests.ts'
import { createReviews, type ReviewSource } from './services/reviews.ts'
import { createSearch, type SearchSource } from './services/search.ts'
import { createSessions, type SessionSource } from './services/sessions.ts'
import { createTasks, type TaskSource } from './services/tasks.ts'
import { createWorkflow, type WorkflowSource } from './services/workflow.ts'

export interface Backend {
	initialize(input: unknown): Promise<Identity>
	source: OverviewSource
	sessions?: SessionSource
	queue?: QueueSource
	requests?: RequestSource
	tasks?: TaskSource
	workflow?: WorkflowSource
	diffs?: DiffSource
	snapshots?: () => Snapshots
	reviews?: ReviewSource
	artifacts?: ArtifactSource
	artifactComments?: ArtifactCommentSource
	orchestrator?: OrchestratorSource
	orchestratorPrompt?: string
	search?: SearchSource
}

export function createHandlers(backend: Backend, notify: (method: string, params: unknown) => void | Promise<void>) {
	let ready = false
	let accountId = ''
	const queue = backend.queue && createQueue(backend.queue, (event) => notify('queue.event', event))
	const requireQueue = () => {
		requireReady()
		if (!queue) throw new ProtocolError(-32603, 'Could not open the queue. Rebuild the bridge.')
		return queue
	}
	const orchestrator =
		backend.orchestrator && createOrchestrator(backend.orchestrator, backend.orchestratorPrompt ?? '')
	const requireOrchestrator = () => {
		requireReady()
		if (!orchestrator) throw new ProtocolError(-32603, 'Could not open the orchestrator. Rebuild the bridge.')
		return orchestrator
	}
	const artifacts =
		backend.artifacts &&
		backend.artifactComments &&
		backend.snapshots &&
		createArtifacts(backend.artifacts, backend.artifactComments, backend.snapshots, (event) =>
			notify('artifact.event', event),
		)
	const requireArtifacts = () => {
		requireReady()
		if (!artifacts) throw new ProtocolError(-32603, 'Could not open artifacts. Rebuild the bridge.')
		return artifacts
	}
	const reviews =
		backend.reviews &&
		backend.snapshots &&
		createReviews(
			backend.reviews,
			backend.snapshots,
			(event) => notify('review.event', event),
			artifacts || undefined,
		)
	const requireReviews = () => {
		requireReady()
		if (!reviews) throw new ProtocolError(-32603, 'Could not open comments. Rebuild the bridge.')
		return reviews
	}
	const diffs =
		backend.diffs &&
		backend.snapshots &&
		createDiffs(backend.diffs, backend.snapshots, (event) => notify('diff.event', event))
	const requireDiffs = () => {
		requireReady()
		if (!diffs) throw new ProtocolError(-32603, 'Could not open captured changes. Rebuild the bridge.')
		return diffs
	}
	const tasks = backend.tasks && createTasks(backend.tasks, () => accountId)
	const workflow = backend.workflow && backend.tasks && createWorkflow(backend.workflow, backend.tasks)
	const requireWorkflow = () => {
		requireReady()
		if (!workflow)
			throw new ProtocolError(
				-32603,
				'Could not open the workflow. Install matching bridge files and restart Neovim.',
			)
		return workflow
	}
	const requireTasks = () => {
		requireReady()
		if (!tasks) throw new ProtocolError(-32603, 'Could not manage tasks. Rebuild the bridge.')
		return tasks
	}
	const requests = backend.requests && createRequests(backend.requests)
	const sessions =
		backend.sessions &&
		createSessions(
			backend.sessions,
			(event) => notify('session.event', event),
			(error) => {
				ready = false
				queue?.closeAll()
				reviews?.clear()
				artifacts?.clear()
				tasks?.clear()
				void diffs?.closeAll()
				overview.close()
				sessions?.closeAll()
				void notify('bridge.disconnected', {
					state: error instanceof ProtocolError && error.code === -32001 ? 'auth-required' : 'offline',
				})
			},
		)
	const overview = createOverview(
		backend.source,
		(event: OverviewEvent) => notify('overview.event', event),
		(error) => {
			ready = false
			reviews?.clear()
			artifacts?.clear()
			tasks?.clear()
			void diffs?.closeAll()
			overview.close()
			sessions?.closeAll()
			void notify('bridge.disconnected', {
				state: error instanceof ProtocolError && error.code === -32001 ? 'auth-required' : 'offline',
			})
		},
	)
	const requireReady = () => {
		if (!ready) throw new ProtocolError(-32001, 'Connect your CLI account before browsing tasks')
	}
	const search =
		backend.search &&
		backend.snapshots &&
		createSearch(
			backend.search,
			backend.snapshots,
			() => sessions?.overlay() ?? [],
			(event) => notify('search.event', event),
		)
	const requireSearch = () => {
		requireReady()
		if (!search)
			throw new ProtocolError(
				-32603,
				'Could not search content. Install matching bridge files and restart Neovim.',
			)
		return search
	}
	const requireSessions = () => {
		requireReady()
		if (!sessions)
			throw new ProtocolError(-32603, 'Could not open the conversation. Rebuild and restart the bridge.')
		return sessions
	}
	return {
		handlers: {
			'bridge.initialize': async (input: unknown) => {
				workflow?.clear()
				search?.clear()
				const params = object(input)
				if (params.protocolVersion !== PROTOCOL_VERSION) {
					throw new ProtocolError(
						-32002,
						'Plugin and bridge versions do not match. Install matching Lua and bridge files, then restart Neovim.',
					)
				}
				if (typeof params.pluginVersion !== 'string')
					throw new ProtocolError(-32602, 'Could not read the plugin version')
				overview.close()
				sessions?.closeAll()
				tasks?.clear()
				void diffs?.closeAll()
				reviews?.clear()
				artifacts?.clear()
				ready = false
				try {
					const identity = await backend.initialize(params.config)
					accountId = identity.accountId
					ready = true
					return { state: 'ready', protocolVersion: PROTOCOL_VERSION, bridgeVersion: VERSION, identity }
				} catch (error) {
					if (error instanceof ProtocolError && error.code === -32001) {
						return { state: 'auth-required', protocolVersion: PROTOCOL_VERSION, bridgeVersion: VERSION }
					}
					throw error
				}
			},
			'overview.subscribe': () => {
				requireReady()
				return overview.subscribe()
			},
			'overview.close': () => {
				overview.close()
				return null
			},
			'session.open': (input: unknown) => requireSessions().open(input),
			'search.start': (input: unknown) => requireSearch().start(input),
			'search.cancel': (input: unknown) => {
				search?.cancel(input)
				return null
			},
			'search.open': (input: unknown) => requireSearch().open(input),
			'queue.open': (input: unknown) => requireQueue().open(input),
			'queue.close': (input: unknown) => requireQueue().close(input),
			'queue.read': (input: unknown) => requireQueue().read(input),
			'queue.write': (input: unknown) => requireQueue().write(input),
			'queue.operation': (input: unknown) => requireQueue().operation(input),
			'orchestrator.validate': (input: unknown) => requireOrchestrator().validate(input),
			'orchestrator.instructions': (input: unknown) => requireOrchestrator().instructions(input),
			'artifact.subscribe': (input: unknown) => requireArtifacts().subscribe(input),
			'artifact.close': (input: unknown) => requireArtifacts().close(input),
			'artifact.open': (input: unknown) => requireArtifacts().open(input),
			'artifact.resolve': (input: unknown) => requireArtifacts().resolvePath(input),
			'artifact.versions': (input: unknown) => requireArtifacts().versions(input),
			'artifact.external': (input: unknown) => requireArtifacts().external(input),
			'artifact.freeze': (input: unknown) => requireArtifacts().freeze(input),
			'artifact.matches': (input: unknown) => requireArtifacts().matches(input),
			'diff.subscribe': (input: unknown) => requireDiffs().subscribe(input),
			'review.freeze': (input: unknown) => requireReviews().freeze(input),
			'review.beginReply': (input: unknown) => requireReviews().beginReply(input),
			'review.restore': (input: unknown) => requireReviews().restore(input),
			'review.saveComment': (input: unknown) => requireReviews().saveComment(input),
			'review.reconcile': (input: unknown) => requireReviews().reconcile(input),
			'review.subscribe': (input: unknown) => requireReviews().subscribe(input),
			'review.close': (input: unknown) => requireReviews().close(input),
			'review.resolve': (input: unknown) => requireReviews().resolve(input),
			'review.prepareDelivery': (input: unknown) => requireReviews().prepareDelivery(input),
			'review.sendPrepared': (input: unknown) => requireReviews().sendPrepared(input),
			'review.sendFeedback': (input: unknown) => requireReviews().sendFeedback(input),
			'diff.open': (input: unknown) => requireDiffs().open(input),
			'diff.display': (input: unknown) => requireDiffs().display(input),
			'diff.closeView': (input: unknown) => requireDiffs().closeView(input),
			'diff.close': (input: unknown) => requireDiffs().close(input),
			'session.close': (input: unknown) => requireSessions().close(input),
			'session.sendPrompt': (input: unknown) => requireSessions().sendPrompt(input),
			'tasks.launchOptions': (input: unknown) => requireTasks().options(input),
			'workflow.inspect': (input: unknown) => requireWorkflow().inspect(input),
			'workflow.prepare': (input: unknown) => requireWorkflow().prepare(input),
			'workflow.create': (input: unknown) => requireWorkflow().create(input),
			'workflow.reconcile': (input: unknown) => requireWorkflow().reconcile(input),
			'tasks.prepare': (input: unknown) => requireTasks().prepare(input),
			'tasks.create': (input: unknown) => requireTasks().create(input),
			'tasks.reconcile': (input: unknown) => requireTasks().reconcile(input),
			'tasks.archived': () => requireTasks().archived(),
			'tasks.rename': (input: unknown) => requireTasks().rename(input),
			'tasks.archive': (input: unknown) => requireTasks().archive(input),
			'tasks.archiveImpact': (input: unknown) => requireTasks().archiveImpact(input),
			'session.interrupt': (input: unknown) => requireTasks().interrupt(input),
			'request.inspect': (input: unknown) => {
				requireReady()
				if (!requests) throw new ProtocolError(-32603, 'Could not load requests. Rebuild the bridge.')
				return requests.inspect(input)
			},
			'request.respond': (input: unknown) => {
				requireReady()
				if (!requests) throw new ProtocolError(-32603, 'Could not respond to the request. Rebuild the bridge.')
				return requests.respond(input)
			},
			'bridge.shutdown': () => {
				workflow?.clear()
				search?.clear()
				queue?.closeAll()
				ready = false
				reviews?.clear()
				artifacts?.clear()
				tasks?.clear()
				void diffs?.closeAll()
				overview.close()
				sessions?.closeAll()
				return null
			},
		},
		close: () => {
			workflow?.clear()
			search?.clear()
			queue?.closeAll()
			ready = false
			reviews?.clear()
			artifacts?.clear()
			tasks?.clear()
			void diffs?.closeAll()
			overview.close()
			sessions?.closeAll()
		},
	}
}
