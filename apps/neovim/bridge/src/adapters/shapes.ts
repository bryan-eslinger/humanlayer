import { ProtocolError } from '../protocol.ts'

type Row = Record<string, unknown>
interface Message {
	key?: string
	value?: Row
	headers: { operation?: string; control?: string }
}

// A reset builds a new map: rows removed during shape rotation must not survive a snapshot.
export class Shape {
	private rows = new Map<string, Row>()
	private offset = '-1'
	private handle: string | undefined
	private live = false
	private cursor: string | undefined
	ready = false
	constructor(private url: string) {}
	current() {
		return [...this.rows.values()]
	}
	async poll(token: string, signal: AbortSignal) {
		const url = new URL(this.url)
		url.searchParams.set('offset', this.offset)
		if (this.handle) url.searchParams.set('handle', this.handle)
		if (this.live) url.searchParams.set('live', 'true')
		if (this.cursor && this.live) url.searchParams.set('cursor', this.cursor)
		const response = await fetch(url, {
			headers: { Authorization: `Bearer ${token}` },
			signal: AbortSignal.any([signal, AbortSignal.timeout(65_000)]),
		})
		if (response.status === 409) {
			await response.body?.cancel()
			this.reset(response.headers.get('electric-handle') ?? undefined)
			return
		}
		if ([401, 403].includes(response.status)) {
			await response.body?.cancel()
			throw new ProtocolError(-32001, 'Log in again for the configured environment, then restart the bridge')
		}
		if (!response.ok) {
			await response.body?.cancel()
			throw new Error('Shape disconnected')
		}
		this.offset = response.headers.get('electric-offset') ?? this.offset
		this.handle = response.headers.get('electric-handle') ?? this.handle
		this.cursor = response.headers.get('electric-cursor') ?? this.cursor
		const messages = response.status === 204 ? [] : ((await response.json()) as Message[])
		for (const message of messages) {
			if (message.headers.control === 'must-refetch') {
				this.reset()
				break
			}
			if (message.headers.control === 'up-to-date') {
				this.ready = true
				this.live = true
			}
			const key = message.key ?? (typeof message.value?.id === 'string' ? message.value.id : '')
			if (!key) continue
			if (message.headers.operation === 'delete') this.rows.delete(key)
			else if (message.headers.operation === 'insert') this.rows.set(key, message.value ?? {})
			else if (message.headers.operation === 'update')
				this.rows.set(key, { ...this.rows.get(key), ...message.value })
		}
	}
	private reset(handle?: string) {
		this.rows.clear()
		this.ready = false
		this.live = false
		this.offset = '-1'
		this.handle = handle
		this.cursor = undefined
	}
}
