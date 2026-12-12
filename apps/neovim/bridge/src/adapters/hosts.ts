import { setTimeout } from 'node:timers/promises'

import type { Host } from '../services/hosts.ts'
import { projectHost } from '../services/hosts.ts'
import { apiClient } from './api.ts'
import type { Config } from './config.ts'

export function hostSource(config: Config, token: () => Promise<string>, accountId: string) {
	return {
		async list(signal?: AbortSignal): Promise<Host[]> {
			const client = apiClient(config.apiOrigin, await token())
			const hosts: Host[] = []
			for (let offset = 0; ; offset += 1000) {
				const page = await client.sync.onlineHosts(
					{
						where: { type: 'comparison', field: ['user_id'], operator: 'eq', value: accountId },
						limit: 1000,
						offset,
					},
					{ signal },
				)
				hosts.push(...page.rows.filter((row) => row.user_id === accountId).map(projectHost))
				if (page.rows.length < 1000) return hosts
			}
		},
		async follow(signal: AbortSignal, publish: (hosts: Host[]) => void) {
			while (!signal.aborted) {
				publish(await this.list(signal))
				await setTimeout(15_000, undefined, { signal })
			}
		},
	}
}
