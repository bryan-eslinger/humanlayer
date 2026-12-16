import {
	applyWrite,
	lockQueueSession,
	lookupQueueOperation,
	pendingSnapshot,
	readPendingQueue,
} from '@humanlayer/db/server/queue-operations'
import { Clock, Effect } from 'effect'

import { mapPostgresErrorToResponse } from '../../../effects/services/postgres/error-mapping'
import { PostgresDb, type PostgresTransaction } from '../../../effects/services/postgres/postgres-db.service'
import { resolveUserDisplayName } from '../../../effects/services/workos/display-name'
import { Sentry } from '../../../instrument'
import {
	getSessionPromptingAccess,
	hasRequiredSessionAccess,
	SessionAccessControl,
} from '../../../lib/session-multiplayer-prompting-auth'
import { effectOrpcBaseOrganizationRequired, requiresBillingEffectMiddleware } from '../../effect-base'
import { ORPCForbiddenError, ORPCNotFoundError } from '../../effect-errors'

const authorizeQueue = Effect.fn('queue.authorize')(function* (
	tx: PostgresTransaction,
	input: {
		sessionId: string
		organizationId: string
		userId: string
		write: boolean
	},
) {
	const session = yield* tx.run(() => lockQueueSession(tx.client, input))
	if (!session) return yield* new ORPCNotFoundError()
	const access = yield* getSessionPromptingAccess(
		tx,
		{
			organizationId: input.organizationId,
			sessionId: input.sessionId,
			actorUserId: input.userId,
		},
		yield* Clock.currentTimeMillis,
	)
	if (access.accessLevel === SessionAccessControl.noAccess) return yield* new ORPCNotFoundError()
	if (input.write && !hasRequiredSessionAccess(access.accessLevel, SessionAccessControl.prompt))
		return yield* new ORPCForbiddenError()
	return access
})

const observeQueueFailure = <A, E, R>(effect: Effect.Effect<A, E, R>) =>
	effect.pipe(
		Effect.tapError(Effect.logError),
		Effect.tapError((error) => Effect.sync(() => Sentry.captureException(error))),
	)

export const readQueueProcedure = effectOrpcBaseOrganizationRequired.sessions.queuedMessages.read.effect(function* ({
	input,
	context,
	errors,
}) {
	const postgres = yield* PostgresDb
	return yield* postgres
		.transaction((tx) =>
			Effect.gen(function* () {
				const scope = {
					...input,
					organizationId: context.auth.organizationId,
					userId: context.auth.userId,
					write: false,
				}
				yield* authorizeQueue(tx, scope)
				return { messages: pendingSnapshot(yield* tx.run(() => readPendingQueue(tx.client, scope))) }
			}),
		)
		.pipe(
			observeQueueFailure,
			Effect.catchTags({
				SessionDoesNotExistError: () => Effect.fail(errors.NOT_FOUND()),
				PostgresDbQueryError: (error) => mapPostgresErrorToResponse(error, errors),
				PostgresDbTransactionError: (error) => mapPostgresErrorToResponse(error, errors),
			}),
		)
})

export const writeQueueProcedure = effectOrpcBaseOrganizationRequired.sessions.queuedMessages.write
	.use(requiresBillingEffectMiddleware)
	.effect(function* ({ input, context, errors }) {
		const postgres = yield* PostgresDb
		return yield* postgres
			.transaction((tx) =>
				Effect.gen(function* () {
					const scope = {
						...input,
						organizationId: context.auth.organizationId,
						userId: context.auth.userId,
						write: true,
					}
					const access = yield* authorizeQueue(tx, scope)
					const authorDisplayName = access.multiplayerPromptingActive
						? yield* resolveUserDisplayName(context.auth.userId)
						: null
					return yield* tx.run(() =>
						applyWrite(tx.client, scope, {
							userId: context.auth.userId,
							authorDisplayName,
							multiplayerPromptingActive: access.multiplayerPromptingActive,
						}),
					)
				}),
			)
			.pipe(
				observeQueueFailure,
				Effect.catchTags({
					SessionDoesNotExistError: () => Effect.fail(errors.NOT_FOUND()),
					PostgresDbQueryError: (error) => mapPostgresErrorToResponse(error, errors),
					PostgresDbTransactionError: (error) => mapPostgresErrorToResponse(error, errors),
				}),
			)
	})

export const queueOperationProcedure = effectOrpcBaseOrganizationRequired.sessions.queuedMessages.operation.effect(
	function* ({ input, context, errors }) {
		const postgres = yield* PostgresDb
		return yield* postgres
			.transaction((tx) =>
				Effect.gen(function* () {
					const scope = {
						...input,
						organizationId: context.auth.organizationId,
						userId: context.auth.userId,
						write: false,
					}
					yield* authorizeQueue(tx, scope)
					return { result: yield* tx.run(() => lookupQueueOperation(tx.client, scope)) }
				}),
			)
			.pipe(
				observeQueueFailure,
				Effect.catchTags({
					SessionDoesNotExistError: () => Effect.fail(errors.NOT_FOUND()),
					PostgresDbQueryError: (error) => mapPostgresErrorToResponse(error, errors),
					PostgresDbTransactionError: (error) => mapPostgresErrorToResponse(error, errors),
				}),
			)
	},
)
