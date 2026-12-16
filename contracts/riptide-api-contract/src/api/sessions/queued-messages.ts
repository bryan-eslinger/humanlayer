import z from 'zod/v4'

import { contractBuilder } from '../../contract-builder'

export const PendingQueueMessageSchema = z.object({ id: z.uuidv7(), content: z.string(), baseline: z.string() })
export const QueueSnapshotSchema = z.object({ messages: z.array(PendingQueueMessageSchema) })
export const QueueOperationResultSchema = z.object({
	changes: z.literal('committed'),
	delivery: z.object({
		state: z.enum(['none', 'pending', 'delivered', 'failed']),
		messageId: z.string().optional(),
		reason: z.string().optional(),
	}),
})
export const QueueWriteInputSchema = z.object({
	sessionId: z.uuidv7(),
	operationId: z.uuidv7(),
	changes: z
		.array(
			z.discriminatedUnion('type', [
				z.object({ type: z.literal('create'), id: z.uuidv7(), content: z.string().min(1) }),
				z.object({
					type: z.literal('update'),
					id: z.uuidv7(),
					expected: z.string(),
					content: z.string().min(1),
				}),
				z.object({ type: z.literal('delete'), id: z.uuidv7(), expected: z.string() }),
			]),
		)
		.max(1000),
	order: z
		.object({ expectedIds: z.array(z.uuidv7()).max(10000), desiredIds: z.array(z.uuidv7()).max(10000) })
		.optional(),
	delivery: z.discriminatedUnion('type', [
		z.object({ type: z.literal('normal') }),
		z.object({ type: z.literal('interrupt'), selectedId: z.uuidv7(), expected: z.string().optional() }),
	]),
})
export const QueueWriteResultSchema = z.discriminatedUnion('kind', [
	z.object({ kind: z.literal('accepted'), result: QueueOperationResultSchema }),
	z.object({ kind: z.literal('rejected'), reason: z.string() }),
])
export const readQueueContract = contractBuilder.input(z.object({ sessionId: z.uuidv7() })).output(QueueSnapshotSchema)
export const writeQueueContract = contractBuilder.input(QueueWriteInputSchema).output(QueueWriteResultSchema)
export const queueOperationContract = contractBuilder
	.input(z.object({ sessionId: z.uuidv7(), operationId: z.uuidv7() }))
	.output(z.object({ result: QueueOperationResultSchema.nullable() }))

export const CreateQueuedMessageInputSchema = z.object({
	sessionId: z.uuidv7(),
	messageId: z.uuidv7().optional(),
	text: z.string().min(1),
})

export const CreateQueuedMessageOutputSchema = z.object({
	transactionId: z.string(),
	success: z.boolean(),
})

export const createQueuedMessageContract = contractBuilder
	.input(CreateQueuedMessageInputSchema)
	.output(CreateQueuedMessageOutputSchema)

export const DeleteQueuedMessageInputSchema = z.object({
	sessionId: z.uuidv7(),
	queuedMessageId: z.uuidv7(),
})

export const DeleteQueuedMessageOutputSchema = z.object({
	transactionId: z.string(),
	success: z.boolean(),
})

export const deleteQueuedMessageContract = contractBuilder
	.input(DeleteQueuedMessageInputSchema)
	.output(DeleteQueuedMessageOutputSchema)

export const UpdateQueuedMessageInputSchema = z.object({
	sessionId: z.uuidv7(),
	queuedMessageId: z.uuidv7(),
	text: z.string().min(1),
})

export const UpdateQueuedMessageOutputSchema = z.object({
	transactionId: z.string(),
	success: z.boolean(),
})

export const updateQueuedMessageContract = contractBuilder
	.input(UpdateQueuedMessageInputSchema)
	.output(UpdateQueuedMessageOutputSchema)
	.errors({
		QUEUED_MESSAGE_UPDATE_FAILED: {
			status: 400,
			data: z.object({ reason: z.enum(['already_delivered']) }),
		},
	})

export const SendNowQueuedMessageInputSchema = z.object({
	sessionId: z.uuidv7(),
	queuedMessageId: z.uuidv7(),
})

export const SendNowQueuedMessageOutputSchema = z.object({
	transactionId: z.string(),
	success: z.boolean(),
})

export const sendNowQueuedMessageContract = contractBuilder
	.input(SendNowQueuedMessageInputSchema)
	.output(SendNowQueuedMessageOutputSchema)
	.errors({
		QUEUED_MESSAGE_SEND_FAILED: {
			status: 409,
			data: z.object({ reason: z.enum(['already_delivered', 'not_pending']) }),
		},
	})
