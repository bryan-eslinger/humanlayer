import type { Host } from './services/hosts.ts'

export const PROTOCOL_VERSION = 10
export const VERSION = '0.1.0'

export type ConversationCoverage = {
	history: 'loading' | 'complete' | 'degraded'
	live: 'connecting' | 'ready' | 'degraded'
	incomplete: boolean
}

export type SemanticEvent = {
	id: string
	order: number
	parentToolUseId: string | null
	state: 'partial' | 'persisted'
} & (
	| { kind: 'message'; role: string; text: string }
	| { kind: 'thinking' | 'system'; text: string }
	| { kind: 'toolCall'; toolUseId: string; name: string; inputText: string }
	| { kind: 'toolResult'; toolUseId: string | null; text: string }
)

export interface Identity {
	accountId: string
	organizationId: string
	environment: string
	apiOrigin: string
	syncOrigin: string
}

export type Entity =
	| Host
	| { kind: 'project'; id: string; name: string }
	| { kind: 'task'; id: string; name: string; projectId: string | null; slug?: string }
	| {
			kind: 'session'
			id: string
			taskId: string
			name: string
			status: string
			hostId: string
			activity?: string
			lastActivityAt?: number
			queuedCount?: number
	  }
	| {
			kind: 'request'
			id: string
			taskId: string
			sessionId: string
			name: string
			requestKind: 'tool' | 'plan' | 'question'
			revision: string
	  }

export type OverviewEvent = {
	subscriptionId: string
	generation: string
	seq: number
} & (
	| { kind: 'snapshot'; entities: Entity[] }
	| { kind: 'upsert'; entity: Entity }
	| { kind: 'remove'; entityId: string }
)

export class ProtocolError extends Error {
	code: number
	constructor(code: number, message: string) {
		super(message)
		this.code = code
	}
}

export function object(input: unknown): Record<string, unknown> {
	if (!input || typeof input !== 'object' || Array.isArray(input)) {
		throw new ProtocolError(-32602, 'Could not read request parameters')
	}
	return input as Record<string, unknown>
}

export function text(input: unknown): string {
	if (typeof input !== 'string' || !input.length) {
		throw new ProtocolError(-32602, 'Could not read a required value')
	}
	return input
}

export function entityKey(entity: Entity): string {
	return `${entity.kind}:${entity.id}`
}
