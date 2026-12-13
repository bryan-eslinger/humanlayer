import assert from 'node:assert/strict'
import { PassThrough } from 'node:stream'
import { test } from 'node:test'
import { setTimeout } from 'node:timers/promises'

import { createHandlers } from '../../bridge/src/handlers.ts'
import { PROTOCOL_VERSION, ProtocolError } from '../../bridge/src/protocol.ts'
import { Decoder, frame, serve } from '../../bridge/src/transport.ts'

test('fragmented frames, coalesced frames, and UTF-8 byte lengths', () => {
	const message = { text: 'café / 日本語' }
	const bytes = frame(message)
	assert.match(bytes.toString(), new RegExp(`Content-Length: ${Buffer.byteLength(JSON.stringify(message))}`))
	const decoder = new Decoder()
	const decoded: unknown[] = []
	for (const byte of Buffer.concat([bytes, bytes])) decoded.push(...decoder.push(Buffer.from([byte])))
	assert.deepEqual(decoded, [message, message])
	assert.deepEqual(new Decoder().push(Buffer.concat([bytes, bytes])), [message, message])
})

test('bad JSON is a parse error; oversized/duplicate headers are rejected', () => {
	assert.deepEqual(new Decoder().push(Buffer.from('Content-Length: 1\r\n\r\n{')), [null])
	assert.throws(() => new Decoder().push(Buffer.from('Content-Length: 999999999\r\n\r\n')))
	assert.throws(() => new Decoder().push(Buffer.from('Content-Length: 1\r\nContent-Length: 1\r\n\r\n{}')))
})

test('allowlist and structured sanitized errors; stdout contains frames only', async () => {
	const input = new PassThrough()
	const output = new PassThrough()
	const messages: Array<Record<string, unknown>> = []
	const decoder = new Decoder()
	output.on('data', (chunk: Buffer) => messages.push(...(decoder.push(chunk) as Array<Record<string, unknown>>)))
	const server = serve(
		input,
		output,
		{
			broken: () => {
				throw new Error('secret-token')
			},
			bad: () => {
				throw new ProtocolError(-32602, 'Could not read parameters')
			},
		},
		() => {},
	)
	for (const [id, method] of ['rpc.forward', 'toString', 'broken', 'bad'].entries()) {
		input.write(frame({ jsonrpc: '2.0', id, method }))
	}
	await setTimeout(10)
	assert.equal(messages.length, 4)
	assert.deepEqual(
		messages.map((m) => (m.error as { code: number }).code),
		[-32601, -32601, -32603, -32602],
	)
	assert.doesNotMatch(JSON.stringify(messages), /secret-token/)
	server.stop()
})

test('handshake rejects mismatched version and disables operations without authentication', async () => {
	let authCalls = 0
	const registry = createHandlers(
		{
			initialize: async () => {
				authCalls++
				throw new ProtocolError(-32001, 'Log in')
			},
			source: {
				follow: async () => {
					throw new Error('Must not subscribe')
				},
			},
		},
		() => {},
	)
	await assert.rejects(
		() => registry.handlers['bridge.initialize']({ protocolVersion: PROTOCOL_VERSION + 1, pluginVersion: '0.1.0' }),
		{
			code: -32002,
		},
	)
	assert.equal(authCalls, 0)
	assert.throws(() => registry.handlers['overview.subscribe'](), { code: -32001 })
	const result = await registry.handlers['bridge.initialize']({
		protocolVersion: PROTOCOL_VERSION,
		pluginVersion: '0.1.0',
	})
	assert.equal(result.state, 'auth-required')
	assert.throws(() => registry.handlers['overview.subscribe'](), { code: -32001 })
	registry.close()
})
