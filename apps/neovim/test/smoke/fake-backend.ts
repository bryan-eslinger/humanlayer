import { appendFileSync, existsSync, unlinkSync, writeFileSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'

import { createHandlers } from '../../bridge/src/handlers.ts'
import type { Entity } from '../../bridge/src/protocol.ts'
import { requestEntities, type RequestDetail } from '../../bridge/src/services/attention.ts'
import { serve } from '../../bridge/src/transport.ts'

const state = process.env.HUMANLAYER_TEST_STATE
if (!state) throw new Error('Test state directory is required')
const owner = join(state, 'child.pid')
if (existsSync(owner)) throw new Error('Two bridge children are running')
writeFileSync(owner, String(process.pid))
const record = (event: string) => appendFileSync(join(state, 'events'), `${event}\n`)
record(`start:${process.pid}`)
let active = false
const sessionFollowers = new Set<string>()
const request = JSON.parse(await readFile(process.env.HUMANLAYER_TEST_REQUEST as string, 'utf8')) as RequestDetail
const pendingRequests = () =>
	[request, { ...request, id: 'request-lost' }].filter((item) => !existsSync(join(state, item.id)))
let publishOverview: (() => void) | undefined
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
				publishOverview = () => {
					if (!signal.aborted) publish([...fixture.entities, ...requestEntities(pendingRequests())])
				}
				publishOverview()
			},
		},
		sessions: {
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
						tool_result_content: 'captured output',
						created_at: 3,
					},
				])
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
				writeFileSync(join(state, request.id), 'resolved')
				if (request.id === 'request-lost') process.exit(0)
				publishOverview?.()
				return 'resolved'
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
