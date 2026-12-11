import { appendFileSync, existsSync, unlinkSync, writeFileSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'

import { createHandlers } from '../../bridge/src/handlers.ts'
import type { Entity } from '../../bridge/src/protocol.ts'
import { serve } from '../../bridge/src/transport.ts'

const state = process.env.HUMANLAYER_TEST_STATE
if (!state) throw new Error('Test state directory is required')
const owner = join(state, 'child.pid')
if (existsSync(owner)) throw new Error('Two bridge children are running')
writeFileSync(owner, String(process.pid))
const record = (event: string) => appendFileSync(join(state, 'events'), `${event}\n`)
record(`start:${process.pid}`)
let active = false
const registry = createHandlers(
	{
		initialize: async () => ({
			accountId: 'test-user',
			organizationId: 'test-org',
			environment: 'local',
			apiOrigin: 'http://localhost:8700',
			syncOrigin: 'http://localhost:8888',
		}),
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
				if (!signal.aborted) publish(fixture.entities)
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
