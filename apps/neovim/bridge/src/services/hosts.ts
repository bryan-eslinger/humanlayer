export interface Host {
	kind: 'host'
	id: string
	name: string
	online: boolean
	capturedAt: number | null
	cpuPct: number | null
	memUsedBytes: number | null
	memTotalBytes: number | null
	diskFreeBytes: number | null
	diskTotalBytes: number | null
	sessionCount: number | null
	activeSessionIds: string[]
	partial: boolean
}

function number(value: unknown): number | null {
	return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : null
}

export function projectHost(row: Record<string, unknown>): Host {
	let stats = row.stats
	if (typeof stats === 'string') {
		try {
			stats = JSON.parse(stats)
		} catch {
			stats = null
		}
	}
	const sample = stats && typeof stats === 'object' && !Array.isArray(stats) ? (stats as Record<string, unknown>) : {}
	const ids = Array.isArray(sample.activeSessionIds)
		? sample.activeSessionIds.filter((id): id is string => typeof id === 'string').slice(0, 100)
		: []
	const count = number(sample.sessionCount)
	return {
		kind: 'host',
		id: String(row.host_id),
		name: typeof row.host_name === 'string' ? row.host_name : String(row.host_id),
		online: row.status === 'online',
		capturedAt: number(sample.capturedAt),
		cpuPct: number(sample.cpuPct) !== null && Number(sample.cpuPct) <= 100 ? Number(sample.cpuPct) : null,
		memUsedBytes: number(sample.memUsedBytes),
		memTotalBytes: number(sample.memTotalBytes),
		diskFreeBytes: number(sample.diskFreeBytes),
		diskTotalBytes: number(sample.diskTotalBytes),
		sessionCount: count,
		activeSessionIds: ids,
		partial: !Array.isArray(sample.activeSessionIds) || ids.length >= 100 || count === null || count > ids.length,
	}
}

export function hostFreshness(host: Host, now = Date.now()): 'offline' | 'unavailable' | 'stale' | 'fresh' {
	if (!host.online) return 'offline'
	if (host.capturedAt === null) return 'unavailable'
	return now - host.capturedAt >= 60_000 || now < host.capturedAt ? 'stale' : 'fresh'
}
