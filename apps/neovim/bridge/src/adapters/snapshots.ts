import { createHash, randomUUID } from 'node:crypto'
import { constants } from 'node:fs'
import { chmod, link, lstat, mkdir, open, rename, unlink } from 'node:fs/promises'
import { isAbsolute, join, parse, relative, sep } from 'node:path'

import type { Identity } from '../protocol.ts'

export const hash = (content: string) => createHash('sha256').update(content).digest('hex')

export function reviewPath(path: string): string {
	if (
		!path ||
		/[\x00-\x1f\x7f\\]/.test(path) ||
		isAbsolute(path) ||
		/^[A-Za-z]:/.test(path) ||
		path.split('/').some((part) => part === '..' || part === '.' || !part)
	)
		throw new Error('Could not open this captured path. Choose a repository-relative file.')
	return path
}

async function privateDirectory(path: string) {
	try {
		await mkdir(path, { mode: 0o700 })
	} catch (error) {
		if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error
	}
	const info = await lstat(path)
	if (!info.isDirectory() || info.isSymbolicLink() || info.uid !== process.getuid?.())
		throw new Error('Could not use private snapshot storage')
	await chmod(path, 0o700)
}

async function readPrivate(path: string) {
	const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW)
	try {
		const info = await file.stat()
		if (!info.isFile() || info.nlink !== 1 || (info.mode & 0o077) !== 0 || info.uid !== process.getuid?.())
			throw new Error('Could not read a private snapshot')
		return await file.readFile('utf8')
	} finally {
		await file.close()
	}
}

async function atomic(path: string, content: string) {
	const temporary = `${path}.${randomUUID()}`
	const file = await open(
		temporary,
		constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW,
		0o600,
	)
	try {
		await file.writeFile(content, 'utf8')
		await file.sync()
	} finally {
		await file.close()
	}
	await rename(temporary, path)
}

export interface Comparison {
	handle: string
	taskId: string
	repoId: string
	path: string
	prevPath?: string
	versionId: string
	oldHash: string
	newHash: string
}

export async function snapshotStore(stateRoot: string, identity: Identity, instance: string) {
	if (!isAbsolute(stateRoot) || !instance) throw new Error('Could not locate private snapshot storage')
	// Reject symbolic links in the supplied ancestry, including an already-existing storage root.
	let ancestor = parse(stateRoot).root
	for (const part of relative(ancestor, stateRoot).split(sep)) {
		ancestor = join(ancestor, part)
		const info = await lstat(ancestor)
		if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('Could not use linked snapshot storage')
	}
	let root = join(stateRoot, 'humanlayer')
	await privateDirectory(root)
	root = join(
		root,
		hash(
			JSON.stringify([
				identity.environment,
				identity.apiOrigin,
				identity.syncOrigin,
				identity.accountId,
				identity.organizationId,
			]),
		),
	)
	await privateDirectory(root)
	root = join(root, 'snapshots')
	await privateDirectory(root)
	const bodies = join(root, 'bodies'),
		comparisons = join(root, 'comparisons'),
		displays = join(root, 'displays')
	for (const directory of [bodies, comparisons, displays]) await privateDirectory(directory)
	const displayRoot = join(displays, hash(instance))
	await privateDirectory(displayRoot)
	const pins = join(root, 'pins')
	await privateDirectory(pins)
	const artifacts = join(root, 'artifacts')
	await privateDirectory(artifacts)
	const address = (directory: string, id: string) => {
		if (!/^[a-f0-9]{64}$/.test(id)) throw new Error('Could not read a snapshot reference')
		return join(directory, id)
	}
	async function immutable(directory: string, content: string) {
		const id = hash(content),
			path = address(directory, id)
		const temporary = `${path}.${randomUUID()}`
		const file = await open(
			temporary,
			constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW,
			0o600,
		)
		try {
			await file.writeFile(content, 'utf8')
			await file.sync()
		} finally {
			await file.close()
		}
		try {
			await link(temporary, path)
		} catch (error) {
			if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error
		} finally {
			await unlink(temporary)
		}
		if ((await readPrivate(path)) !== content) throw new Error('Could not verify immutable snapshot storage')
		return id
	}
	async function body(id: string) {
		const content = await readPrivate(address(bodies, id))
		if (hash(content) !== id) throw new Error('Could not verify a snapshot body')
		return content
	}
	return {
		async captureArtifact(
			metadata: { taskId: string; artifactId: string; fileName: string; versionId?: string },
			content: string,
		) {
			const value = { ...metadata, contentHash: await immutable(bodies, content) }
			return { ...value, handle: await immutable(artifacts, JSON.stringify(value)) }
		},
		async restoreArtifact(handle: string) {
			const content = await readPrivate(address(artifacts, handle))
			if (hash(content) !== handle) throw new Error('Could not verify captured artifact storage')
			const value = JSON.parse(content) as {
				taskId: string
				artifactId: string
				fileName: string
				versionId?: string
				contentHash: string
			}
			return { ...value, handle, content: await body(value.contentHash) }
		},
		async pin(handle: string, draftId: string) {
			// Pins are durable and deliberately not pruned. A missing remote stream is not a release.
			await atomic(join(pins, hash(draftId)), handle)
		},
		async capture(
			metadata: Omit<Comparison, 'handle' | 'oldHash' | 'newHash'>,
			oldBody: string,
			newBody: string,
		): Promise<Comparison> {
			reviewPath(metadata.path)
			if (metadata.prevPath) reviewPath(metadata.prevPath)
			const value = {
				...metadata,
				oldHash: await immutable(bodies, oldBody),
				newHash: await immutable(bodies, newBody),
			}
			return { ...value, handle: await immutable(comparisons, JSON.stringify(value)) }
		},
		async restore(handle: string): Promise<Comparison> {
			const content = await readPrivate(address(comparisons, handle))
			if (hash(content) !== handle) throw new Error('Could not verify a captured comparison')
			const comparison = JSON.parse(content) as Comparison
			await body(comparison.oldHash)
			await body(comparison.newHash)
			return { ...comparison, handle }
		},
		async display(comparison: Comparison, viewId: string) {
			const prefix = `${hash(viewId)}-${randomUUID()}`,
				oldPath = join(displayRoot, `${prefix}-old`),
				newPath = join(displayRoot, `${prefix}-new`)
			await atomic(oldPath, await body(comparison.oldHash))
			await atomic(newPath, await body(comparison.newHash))
			return { ...comparison, oldPath, newPath }
		},
		body,
	}
}
export type Snapshots = Awaited<ReturnType<typeof snapshotStore>>
