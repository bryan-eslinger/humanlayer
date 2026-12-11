import { mkdir } from 'node:fs/promises'

await mkdir(new URL('./dist/', import.meta.url), { recursive: true })
for (const [entrypoint, name] of [
	['bridge/src/main.ts', 'bridge.js'],
	['test/smoke/fake-backend.ts', 'test-bridge.js'],
] as const) {
	const result = await Bun.build({
		entrypoints: [new URL(entrypoint, import.meta.url).pathname],
		target: 'node',
		format: 'esm',
		outdir: new URL('./dist/', import.meta.url).pathname,
		naming: name,
	})
	if (!result.success) throw new AggregateError(result.logs, 'Could not build the bridge')
}
