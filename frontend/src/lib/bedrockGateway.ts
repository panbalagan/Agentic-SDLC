// A deployment can send API-key inference to a Bedrock gateway instead of Amazon Bedrock
// (Terraform `bedrock_gateway_url`). Bedrock keys are then gateway keys, and only Claude Code
// can use them: OpenCode and Codex always call AWS endpoints.

/** Host of the Bedrock gateway for display and network allowlists; null without a gateway. */
export function bedrockGatewayHost(url?: string | null): string | null {
  if (!url) return null;
  try {
    return new URL(url).host;
  } catch {
    return url;
  }
}

/**
 * Wording of the field that holds a Bedrock key: an Amazon Bedrock API key, or with a gateway
 * the key of that gateway.
 */
export function bedrockKeyFieldCopy(gatewayHost: string | null) {
  if (gatewayHost) {
    return {
      label: 'Bedrock Gateway Key',
      emptyPlaceholder: 'Enter the gateway key',
      rotatePlaceholder: 'Enter a new key to rotate, or leave blank',
      helpText: `Sent to the Bedrock gateway at ${gatewayHost}. Enables Claude Code; OpenCode and Codex cannot use a gateway.`,
    };
  }
  return {
    label: 'Bedrock Bearer Token',
    emptyPlaceholder: 'Enter AWS_BEARER_TOKEN_BEDROCK value',
    rotatePlaceholder: 'Enter a new token to rotate, or leave blank',
    helpText: 'Enables Claude Code, OpenCode and Codex.',
  };
}

/** Why the runtime reports an installed, authenticated CLI as unavailable. */
export const BEDROCK_GATEWAY_UNAVAILABLE = 'not supported by the Bedrock gateway';

// ── Microsoft Foundry ──
// A deployment can instead send API-key inference to Claude models in Microsoft Foundry
// (Terraform `foundry_base_url`). The Bedrock key field then holds a Foundry API key, which,
// like a gateway key, only Claude Code can use.

/** Wording of the Bedrock key field when it holds a Microsoft Foundry API key. */
export function foundryKeyFieldCopy(foundryHost: string) {
  return {
    label: 'Microsoft Foundry API Key',
    emptyPlaceholder: 'Enter the Foundry API key',
    rotatePlaceholder: 'Enter a new key to rotate, or leave blank',
    helpText: `Sent to Claude in Microsoft Foundry at ${foundryHost}. Enables Claude Code; OpenCode and Codex cannot use a Foundry key.`,
  };
}

/** Where a key in the Bedrock field is sent, for labels, placeholders and allowlists. */
export function inferenceKeyEndpoint(
  settings?: {
    bedrockGatewayUrl?: string | null;
    foundryBaseUrl?: string | null;
  } | null,
): { kind: 'foundry' | 'gateway'; host: string } | null {
  const foundry = bedrockGatewayHost(settings?.foundryBaseUrl);
  if (foundry) return { kind: 'foundry', host: foundry };
  const gateway = bedrockGatewayHost(settings?.bedrockGatewayUrl);
  return gateway ? { kind: 'gateway', host: gateway } : null;
}

/** Field copy for the Bedrock key slot, whatever endpoint its key belongs to. */
export function keyFieldCopyFor(endpoint: ReturnType<typeof inferenceKeyEndpoint>) {
  if (endpoint?.kind === 'foundry') return foundryKeyFieldCopy(endpoint.host);
  return bedrockKeyFieldCopy(endpoint?.host ?? null);
}

/** Why the runtime reports an installed, authenticated CLI as unavailable with Foundry. */
export const MICROSOFT_FOUNDRY_UNAVAILABLE = 'not supported with Microsoft Foundry';

/** Display text for a runtime `unavailableReason`, or null for one this UI does not know. */
export function keyEndpointUnavailableText(reason?: string | null): string | null {
  if (reason === 'bedrock-gateway') return BEDROCK_GATEWAY_UNAVAILABLE;
  if (reason === 'microsoft-foundry') return MICROSOFT_FOUNDRY_UNAVAILABLE;
  return null;
}
