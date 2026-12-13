import assert from 'node:assert/strict'
import { test } from 'node:test'

import { resolveWorkOSTokenWithDeps } from '../../../cli/src/auth/index'

test('shared CLI resolver refreshes and saves without changing stored identity', async () => {
	const stored = {
		access_token: 'expired',
		refresh_token: 'refresh',
		expires_at: 0,
		user_id: 'user',
		organization_id: 'org',
	}
	let saved: unknown
	const result = await resolveWorkOSTokenWithDeps(
		'local',
		{
			apiOrigin: 'http://localhost:8700',
			syncOrigin: '',
			appOrigin: '',
			cloudOrigin: '',
			workosClientId: '',
		},
		{
			load: async () => stored,
			save: async (_environment, value) => {
				saved = value
			},
			refresh: async (origin, token) => {
				assert.equal(origin, 'http://localhost:8700')
				assert.equal(token, 'refresh')
				return { accessToken: 'new-access', refreshToken: 'new-refresh' }
			},
		},
	)
	assert.equal(result.user_id, 'user')
	assert.equal(result.organization_id, 'org')
	assert.equal(result.access_token, 'new-access')
	assert.deepEqual(saved, result)
})
