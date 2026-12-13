import { RiptideApiContract } from '@humanlayer/riptide-api-contract/contract-router'
import { createORPCClient } from '@orpc/client'
import { OpenAPILink } from '@orpc/openapi-client/fetch'

import type { ApiORPCClient } from '../../../../cli/src/orpc/client'

export function apiClient(origin: string, token?: string): ApiORPCClient {
	return createORPCClient(
		new OpenAPILink(RiptideApiContract, {
			url: `${origin}/rpc/api/v1`,
			headers: token ? { Authorization: `Bearer ${token}` } : {},
		}),
	) as ApiORPCClient
}
