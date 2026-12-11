import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'

import { createAuth } from '../../bridge/src/adapters/auth.ts'
import { configFrom } from '../../bridge/src/adapters/config.ts'

const config = configFrom({
	environment: 'local',
	apiOrigin: 'http://localhost:8700',
	syncOrigin: 'http://localhost:8888',
})
const session = {
	access_token: 'private',
	refresh_token: 'refresh-private',
	user_id: 'user',
	organization_id: 'workos-org',
	expires_at: Date.now() + 3600000,
}

test('verified account scope contains no credentials and subsequent identity changes stop access', async () => {
	let userId = 'user'
	const auth = createAuth(config, {
		resolve: async () => session,
		verify: async (_config, token) => {
			assert.equal(token, 'private')
			return { userId, organizationId: 'db-org', workosOrganizationId: 'workos-org' }
		},
	})
	assert.deepEqual(await auth.initialize(), { accountId: 'user', organizationId: 'db-org', ...config })
	assert.equal(await auth.token(), 'private')
	assert.doesNotMatch(JSON.stringify(await auth.initialize()), /private|token/)
	userId = 'another-user'
	await assert.rejects(auth.token, { code: -32001 })
})

test('missing login becomes auth-required, not a credential-bearing error', async () => {
	const auth = createAuth(config, {
		resolve: async () => {
			throw new Error('private-token')
		},
		verify: async () => {
			throw new Error('Must not verify')
		},
	})
	await assert.rejects(auth.initialize, (error: unknown) => {
		assert.equal((error as { code: number }).code, -32001)
		assert.doesNotMatch(String(error), /private-token/)
		return true
	})
})

test('configuration has no guessed endpoints or remote plaintext credentials', () => {
	assert.throws(() => configFrom({ environment: 'prod' }))
	assert.throws(() => configFrom({ ...config, apiOrigin: 'http://remote.example' }))
	assert.throws(() => configFrom({ ...config, syncOrigin: 'https://user:pass@example.com' }))
	assert.throws(() => configFrom({ ...config, apiOrigin: 'invalid' }), { code: -32602 })
})

test('production adapter imports the CLI resolver/storage, never the macro entrypoint at runtime', async () => {
	const source = await readFile(new URL('../../bridge/src/adapters/auth.ts', import.meta.url), 'utf8')
	assert.match(source, /resolveWorkOSTokenWithDeps/)
	assert.match(source, /load: loadSession,\s+save: saveSession/)
	assert.doesNotMatch(source, /import\([^)]*macros|session-sdk-auth/)
})
