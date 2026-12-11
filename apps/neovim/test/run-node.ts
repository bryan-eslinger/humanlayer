import { spawnSync } from 'node:child_process'
import { existsSync, realpathSync } from 'node:fs'
import { delimiter, join } from 'node:path'

// `bun --bun run` puts a Bun-as-Node shim first in PATH. Tests must exercise real Node.
const candidates = process.env.HUMANLAYER_TEST_NODE
	? [process.env.HUMANLAYER_TEST_NODE]
	: (process.env.PATH ?? '').split(delimiter).map((directory) => join(directory, 'node'))
const node = candidates.find((candidate) => {
	if (!existsSync(candidate) || realpathSync(candidate) === realpathSync(process.execPath)) return false
	const check = spawnSync(
		candidate,
		['-p', '!process.versions.bun && Number(process.versions.node.split(".")[0]) >= 24'],
		{ encoding: 'utf8' },
	)
	return check.status === 0 && check.stdout.trim() === 'true'
})
if (!node) throw new Error('Node 24+ is required. Set HUMANLAYER_TEST_NODE to its executable path.')
const result = spawnSync(node, ['--import', 'tsx', ...process.argv.slice(2)], {
	stdio: 'inherit',
	env: { ...process.env, HUMANLAYER_TEST_NODE: node },
})
if (result.error) throw result.error
process.exit(result.status ?? 1)
