import { randomUUID } from 'node:crypto'

import { entityKey, type Entity, type OverviewEvent } from '../protocol.ts'

export interface OverviewSource {
	follow(signal: AbortSignal, publish: (entities: Entity[]) => void): Promise<void>
}

export function createOverview(
	source: OverviewSource,
	notify: (event: OverviewEvent) => void,
	failed: (error: unknown) => void,
) {
	let active: AbortController | undefined
	return {
		subscribe() {
			active?.abort()
			const controller = new AbortController()
			active = controller
			const subscriptionId = randomUUID()
			const generation = randomUUID()
			let seq = 0
			let previous: Map<string, Entity> | undefined
			// Run after the subscribe response so Lua can install the subscription identity first.
			setImmediate(() => {
				if (controller.signal.aborted) return
				void source
					.follow(controller.signal, (entities) => {
						if (controller.signal.aborted) return
						const next = new Map(entities.map((entity) => [entityKey(entity), entity]))
						const envelope = () => ({ subscriptionId, generation, seq: ++seq })
						if (!previous) notify({ ...envelope(), kind: 'snapshot', entities })
						else {
							for (const id of previous.keys()) {
								if (!next.has(id)) notify({ ...envelope(), kind: 'remove', entityId: id })
							}
							for (const [id, entity] of next) {
								if (JSON.stringify(entity) !== JSON.stringify(previous.get(id))) {
									notify({ ...envelope(), kind: 'upsert', entity })
								}
							}
						}
						previous = next
					})
					.catch((error: unknown) => {
						if (!controller.signal.aborted) failed(error)
					})
			})
			return { subscriptionId, generation }
		},
		close() {
			active?.abort()
			active = undefined
		},
	}
}
