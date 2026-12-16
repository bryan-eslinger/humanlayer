import { ProtocolError, object, text } from '../protocol.ts'

export interface LaunchModel {
	provider: string
	value: string
	label: string
	effortLevels: string[]
	supportsAutoMode: boolean
}
export function launchSettings(models: LaunchModel[], input: unknown) {
	const params = object(input)
	const agent = text(params.agent)
	const provider = agent === 'claude' ? 'anthropic' : 'codex'
	const model = models.find((item) => item.provider === provider && item.value === params.model)
	if (!['claude', 'codelayer', 'fold'].includes(agent) || params.provider !== provider || !model)
		throw new ProtocolError(-32602, 'Choose an available agent and model on this host')
	if (params.effort != null && !model.effortLevels.includes(text(params.effort)))
		throw new ProtocolError(-32602, 'Choose an effort supported by this model')
	if (
		!['default', 'accept_edits', 'auto', 'bypass'].includes(text(params.permissionsMode)) ||
		(params.permissionsMode === 'auto' && (agent !== 'claude' || !model.supportsAutoMode))
	)
		throw new ProtocolError(-32602, 'Choose a permission mode supported by this agent and model')
	return {
		codingAgent: agent as 'claude' | 'codelayer' | 'fold',
		provider,
		model: model.value,
		effort: params.effort == null ? undefined : text(params.effort),
		permissionsMode: params.permissionsMode as 'default' | 'accept_edits' | 'auto' | 'bypass',
	}
}
