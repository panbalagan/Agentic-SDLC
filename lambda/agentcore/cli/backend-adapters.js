import { credentialProviderForCli, normalizeEndpoint } from '../../shared/agent-auth-contracts.js';
import { bedrockGatewayUrl, foundryBaseUrl } from '../../shared/agent-credential-lease.js';

// ── Bedrock gateway ──
// A gateway that accepts Bedrock InvokeModel requests and authenticates them with a Bearer key
// in place of AWS credentials. Its URL is a deployment setting (BEDROCK_GATEWAY_URL, Terraform
// bedrock_gateway_url), like the inference region. While it is set, every Bedrock API key is a
// gateway key: the broker leases it as gateway-key material (agent-credential-lease.js), and
// Keys deliver that under BEDROCK_GATEWAY_TOKEN_ENV and never under the AWS name.
// Only a driver that can be pointed at the gateway reads that name, so a CLI that always
// calls AWS endpoints cannot send the key there.
// Its own name, apart from the token of the gateway backend below, so that one never reads as
// the other. Keys declare it a controlled env name, which keeps it out of ambient env, custom
// MCP servers and MCP secret references.
export const BEDROCK_GATEWAY_TOKEN_ENV = 'AIDLC_BEDROCK_GATEWAY_TOKEN';
// OpenCode and Codex have no setting that replaces the AWS endpoint and its authentication.
const BEDROCK_GATEWAY_CLIS = Object.freeze(['claude']);

// The gateway this invocation's Bedrock key belongs to. Null when it calls AWS directly: no
// gateway is configured, or it authenticates without an API key.
export const invocationBedrockGateway = (env = {}) =>
  env[BEDROCK_GATEWAY_TOKEN_ENV] ? bedrockGatewayUrl(env) : null;

// True for a Bedrock CLI that this invocation's gateway key cannot serve.
export const blockedByBedrockGateway = (cli, env = {}) =>
  credentialProviderForCli(cli) === 'bedrock' &&
  !BEDROCK_GATEWAY_CLIS.includes(cli) &&
  Boolean(invocationBedrockGateway(env));

// ── Microsoft Foundry ──
// Claude models deployed in Microsoft Foundry (FOUNDRY_BASE_URL, Terraform foundry_base_url).
// The broker leases a Bedrock-slot key as foundry-key material (agent-credential-lease.js), and
// Keys deliver it under FOUNDRY_API_KEY_ENV. Like the gateway token, it has its own name so it
// never reads as an Amazon Bedrock key, and only the Claude Code driver maps it to the variable
// Claude Code reads (ANTHROPIC_FOUNDRY_API_KEY). OpenCode and Codex have no Foundry mode for
// Claude, so they cannot use the key.
export const FOUNDRY_API_KEY_ENV = 'AIDLC_FOUNDRY_API_KEY';
const FOUNDRY_CLIS = Object.freeze(['claude']);

// The Foundry endpoint this invocation's key belongs to. Null when the invocation has no
// Foundry key (no Foundry configured, or a credential that is not a Foundry key).
export const invocationFoundry = (env = {}) =>
  env[FOUNDRY_API_KEY_ENV] ? foundryBaseUrl(env) : null;

// True for a Bedrock CLI that this invocation's Foundry key cannot serve.
export const blockedByFoundry = (cli, env = {}) =>
  credentialProviderForCli(cli) === 'bedrock' &&
  !FOUNDRY_CLIS.includes(cli) &&
  Boolean(invocationFoundry(env));

// Why a Bedrock CLI cannot use this invocation's key: the endpoint the key belongs to, or null.
// The values are the capability `unavailableReason` codes the UI explains.
export const keyEndpointBlock = (cli, env = {}) => {
  if (blockedByFoundry(cli, env)) return 'microsoft-foundry';
  if (blockedByBedrockGateway(cli, env)) return 'bedrock-gateway';
  return null;
};

export const BEDROCK_BACKEND = Object.freeze({
  id: 'bedrock',
  model(cli, model) {
    if (!model) return null;
    const value = String(model);
    return cli === 'opencode' && !value.includes('/') ? `amazon-bedrock/${value}` : value;
  },
  codexOverrides: ['-c', 'model_provider="amazon-bedrock"', '-c', 'approval_policy="never"'],
});

// A backend contract exercised against controlled endpoints. Registering a
// runtime adapter does not make a product mode selectable: broker/provider and
// environment qualification are separate capability gates.
export const createGatewayBackend = ({ endpoint, tokenEnv = 'AIDLC_GATEWAY_TOKEN' }) => {
  const baseUrl = normalizeEndpoint(endpoint);
  if (!/^[A-Z][A-Z0-9_]*$/.test(tokenEnv))
    throw new Error('Gateway token environment name is invalid');
  const providerId = 'aidlc-gateway';
  return Object.freeze({
    id: 'gateway',
    model(cli, model) {
      return model
        ? cli === 'opencode' && !String(model).startsWith(`${providerId}/`)
          ? `${providerId}/${model}`
          : String(model)
        : null;
    },
    envForAuth(cli, env) {
      if (cli === 'claude')
        return {
          ANTHROPIC_BASE_URL: baseUrl,
          ANTHROPIC_AUTH_TOKEN: env[tokenEnv] ?? '',
          CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
          IS_SANDBOX: '1',
        };
      return { [tokenEnv]: env[tokenEnv] ?? '' };
    },
    opencodeConfiguration: {
      provider: {
        [providerId]: {
          npm: '@ai-sdk/openai-compatible',
          name: 'Configured gateway',
          options: { baseURL: baseUrl, apiKey: `{env:${tokenEnv}}` },
        },
      },
    },
    codexOverrides: [
      '-c',
      `model_provider=${JSON.stringify(providerId)}`,
      '-c',
      'approval_policy="never"',
      '-c',
      `model_providers.${providerId}.name="Configured gateway"`,
      '-c',
      `model_providers.${providerId}.base_url=${JSON.stringify(baseUrl)}`,
      '-c',
      `model_providers.${providerId}.env_key=${JSON.stringify(tokenEnv)}`,
      '-c',
      `model_providers.${providerId}.wire_api="responses"`,
    ],
  });
};
