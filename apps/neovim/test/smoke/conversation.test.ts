import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { access, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout } from 'node:timers/promises'

export async function concurrentDrafts(nvim: string, args: string[], env: NodeJS.ProcessEnv, cwd: string) {
	const run = (role: string) =>
		new Promise<void>((resolve, reject) => {
			const child = spawn(nvim, args, {
				cwd,
				env: { ...env, HUMANLAYER_TEST_SUITE: 'draft-concurrency', HUMANLAYER_TEST_WRITER: role },
				stdio: ['ignore', 'pipe', 'pipe'],
			})
			let output = ''
			child.stdout.on('data', (chunk) => {
				output += String(chunk)
			})
			child.stderr.on('data', (chunk) => {
				output += String(chunk)
			})
			child.once('error', reject)
			child.once('exit', (code) => {
				if (code === 0) resolve()
				else reject(new Error(`Concurrent draft ${role}: ${output}`))
			})
		})
	await run('seed')
	const writers = Promise.all([run('editor-A'), run('editor-B')])
	const state = env.HUMANLAYER_TEST_STATE as string
	for (const role of ['editor-A', 'editor-B']) {
		let ready = false
		for (let attempt = 0; attempt < 100; attempt++) {
			try {
				await access(join(state, `ready-${role}`))
				ready = true
				break
			} catch {
				await setTimeout(20)
			}
		}
		assert(ready, `Concurrent editor ${role} did not load the shared draft`)
	}
	await writeFile(join(state, 'write-gate'), 'write')
	await writers
	await run('verify')
}

export function verifyConversation(events: string[]) {
	assert.equal(
		events.filter((event) => event === 'stop:s1').length,
		1,
		'Stop dispatches once without submitting or replaying drafts',
	)
	assert.deepEqual(
		events.filter((event) => event.startsWith('send:')),
		['send:send:normal smoke prompt', 'send:interrupt_and_send:interrupt smoke prompt', 'send:send:lose-response'],
		'Editor/bridge recovery must never replay an accepted prompt',
	)
	let followers = 0
	for (const event of events) {
		if (event === 'session-open:s1') followers++
		if (event === 'session-close:s1') followers--
		assert(followers >= 0 && followers <= 1, 'One session follower per open session, including recovery')
	}
	assert.equal(followers, 0)
	assert(
		events.filter((event) => event === 'session-open:s1').length >= 4,
		'Restore interests after bridge and editor restart',
	)
}
