import type { WorkOSSession } from '../../../../cli/src/auth/storage'
import { ProtocolError, type Identity } from '../protocol.ts'
import type { Config } from './config.ts'

export interface AuthDeps {
	resolve(config: Config): Promise<WorkOSSession>
	verify(
		config: Config,
		token: string,
	): Promise<{ userId: string; organizationId: string; workosOrganizationId: string }>
}

export function createAuth(config: Config, deps: AuthDeps) {
	let identity: Identity | undefined
	async function token() {
		let session: WorkOSSession
		try {
			session = await deps.resolve(config)
		} catch {
			throw new ProtocolError(
				-32001,
				'Run humanlayer login for the configured environment, then restart the bridge',
			)
		}
		let verified: Awaited<ReturnType<AuthDeps['verify']>>
		try {
			verified = await deps.verify(config, session.access_token)
		} catch (error) {
			if (error && typeof error === 'object' && 'status' in error && [401, 403].includes(Number(error.status))) {
				throw new ProtocolError(-32001, 'Log in again for the configured environment, then restart the bridge')
			}
			throw error
		}
		if (
			!verified.userId ||
			!verified.organizationId ||
			verified.userId !== session.user_id ||
			verified.workosOrganizationId !== session.organization_id
		) {
			throw new ProtocolError(-32001, 'Your CLI account changed. Log in again, then restart the bridge.')
		}
		const next = {
			accountId: verified.userId,
			organizationId: verified.organizationId,
			environment: config.environment,
			apiOrigin: config.apiOrigin,
			syncOrigin: config.syncOrigin,
		}
		if (identity && JSON.stringify(identity) !== JSON.stringify(next)) {
			throw new ProtocolError(-32001, 'Your CLI account changed. Restart the bridge to switch accounts.')
		}
		identity = next
		return session.access_token
	}
	return {
		token,
		async initialize() {
			await token()
			return identity as Identity
		},
	}
}

export async function cliAuthDeps(): Promise<AuthDeps> {
	const { resolveWorkOSTokenWithDeps } = await import('../../../../cli/src/auth/index')
	const { loadSession, saveSession } = await import('../../../../cli/src/auth/storage')
	const { apiClient } = await import('./api.ts')
	return {
		resolve: (config) =>
			resolveWorkOSTokenWithDeps(
				config.environment,
				{
					...config,
					workosClientId: '',
					cloudOrigin: '',
					appOrigin: '',
				},
				{
					load: loadSession,
					save: saveSession,
					refresh: (origin, refreshToken) => apiClient(origin).auth.token.refresh({ refreshToken }),
				},
			),
		verify: (config, token) => apiClient(config.apiOrigin, token).auth.user.info({}),
	}
}
