import type { Readable, Writable } from 'node:stream'

import { ProtocolError, object } from './protocol.ts'

export const MAX_FRAME = 16 * 1024 * 1024

export function frame(message: unknown): Buffer {
	const body = Buffer.from(JSON.stringify(message), 'utf8')
	if (body.length > MAX_FRAME) throw new Error('Frame exceeds transport limit')
	return Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body])
}

export class Decoder {
	private pending = Buffer.alloc(0)
	push(chunk: Buffer): unknown[] {
		this.pending = Buffer.concat([this.pending, chunk])
		const messages: unknown[] = []
		while (true) {
			const end = this.pending.indexOf('\r\n\r\n')
			if (end < 0) {
				if (this.pending.length > 8192) throw new Error('Invalid frame header')
				break
			}
			const header = this.pending.subarray(0, end).toString('ascii')
			const lengths = [...header.matchAll(/^Content-Length: (\d+)$/gim)]
			const length = Number(lengths[0]?.[1])
			if (lengths.length !== 1 || !Number.isSafeInteger(length) || length > MAX_FRAME) {
				throw new Error('Invalid frame length')
			}
			if (this.pending.length < end + 4 + length) break
			const body = this.pending.subarray(end + 4, end + 4 + length)
			this.pending = this.pending.subarray(end + 4 + length)
			try {
				messages.push(JSON.parse(body.toString('utf8')))
			} catch {
				messages.push(null)
			}
		}
		return messages
	}
}

export type Handler = (params: unknown) => unknown

export function serve(input: Readable, output: Writable, handlers: Record<string, Handler>, close: () => void) {
	const decoder = new Decoder()
	let stopped = false
	const send = (message: unknown) => {
		if (!stopped) output.write(frame(message))
	}
	const notify = (method: string, params: unknown): void | Promise<void> => {
		if (stopped) return
		if (output.write(frame({ jsonrpc: '2.0', method, params }))) return
		return new Promise((resolve) => {
			const done = () => {
				output.off('drain', done)
				output.off('close', done)
				output.off('error', done)
				resolve()
			}
			output.once('drain', done)
			output.once('close', done)
			output.once('error', done)
		})
	}
	async function dispatch(message: unknown) {
		let id: string | number | null = null
		let notification = false
		try {
			if (message === null) throw new ProtocolError(-32700, 'Could not read the request')
			const request = object(message)
			const requestId = request.id ?? null
			if (
				request.jsonrpc !== '2.0' ||
				typeof request.method !== 'string' ||
				(requestId !== null && typeof requestId !== 'number' && typeof requestId !== 'string')
			) {
				throw new ProtocolError(-32600, 'Could not read the request')
			}
			id = requestId as string | number | null
			notification = !('id' in request)
			if (!Object.hasOwn(handlers, request.method)) {
				throw new ProtocolError(-32601, 'Could not find this operation')
			}
			const result = await handlers[request.method](request.params)
			if (!notification) send({ jsonrpc: '2.0', id, result: result ?? null })
		} catch (error) {
			if (!notification)
				send({
					jsonrpc: '2.0',
					id,
					error: {
						code: error instanceof ProtocolError ? error.code : -32603,
						message:
							error instanceof ProtocolError
								? error.message
								: 'Could not complete the operation. Restart the bridge to reconnect.',
					},
				})
		}
	}
	input.on('data', (chunk: Buffer) => {
		try {
			for (const message of decoder.push(chunk)) void dispatch(message)
		} catch {
			stop()
			input.destroy()
		}
	})
	function stop() {
		if (stopped) return
		stopped = true
		close()
	}
	input.on('end', stop)
	input.on('error', stop)
	output.on('error', stop)
	return { notify, stop }
}
