// Microsoft Foundry (FOUNDRY_BASE_URL): a key in the Bedrock slot becomes a Foundry API key,
// which the broker leases as foundry-key material. Like bedrock-gateway.test.js, these tests
// follow one key from the broker response through lease preparation to each CLI's child
// environment, because the contract is about where that key can and cannot end up.
import { describe, it, expect, vi } from 'vitest';
import { authenticatedClis, resolveInvocationAgentAuth } from '../auth-resolver.js';
import { AGENT_AUTH_MODES } from '../command-registry.js';
import { capabilities } from '../commands/capabilities.js';
import { claudeDriver, codexDriver, kiroDriver, opencodeDriver } from '../cli/drivers.js';
import { childEnvironment } from '../cli/environment.js';
import { RESERVED_MCP_ENV_KEYS } from '../mcp-secret-resolver.js';
import { CUSTOM_MCP_AUTH_ENV_SCRUB } from '../stage-materializer.js';
import { foundryModelAliases, resolveModelId, resolveStageModel } from '../model-resolver.js';
import {
  apiKeyLease,
  bedrockGatewayKeyLease,
  foundryBaseUrl,
  foundryKeyLease,
} from '../../shared/agent-credential-lease.js';
import { redeemAgentBinding } from '../../shared/agent-auth-redemption.js';

const FOUNDRY = 'https://contoso-ai.services.azure.com/anthropic';
const KEY = 'foundry-test-key';
const installed = ['claude', 'kiro', 'opencode', 'codex'];
const bedrock = { provider: 'bedrock', source: 'platform' };
const kiro = { provider: 'kiro', source: 'space' };
const keyed = (binding, value) => ({ binding, value, lease: apiKeyLease(value) });
// What the broker sends for a Bedrock-slot key in a deployment with Foundry: no `value`.
const foundryKeyed = (value, endpoint = FOUNDRY) => ({
  binding: bedrock,
  lease: foundryKeyLease(apiKeyLease(value), endpoint),
});
const brokerCredentials = (env) => [
  env.FOUNDRY_BASE_URL ? foundryKeyed(KEY) : keyed(bedrock, KEY),
  keyed(kiro, 'ksk_kiro'),
];

const prepare = (env, credentials = brokerCredentials(env), leaseAdapters = undefined) =>
  resolveInvocationAgentAuth({
    authMode: AGENT_AUTH_MODES.CAPABILITIES,
    payload: {
      projectId: 'p-1',
      credentialBindings: Object.fromEntries(
        credentials.map(({ binding }) => [binding.provider, binding]),
      ),
      agentCredentialGrant: 'grant',
    },
    env,
    broker: async () => ({
      purpose: 'capabilities',
      projectId: 'p-1',
      executionId: null,
      credentials,
    }),
    ...(leaseAdapters ? { leaseAdapters } : {}),
  });

describe('Microsoft Foundry endpoint setting', () => {
  it('normalizes the endpoint and requires the /anthropic path', () => {
    expect(foundryBaseUrl({ FOUNDRY_BASE_URL: `${FOUNDRY}/` })).toBe(FOUNDRY);
    expect(foundryBaseUrl({})).toBeNull();
    expect(() =>
      foundryBaseUrl({ FOUNDRY_BASE_URL: 'https://contoso-ai.services.azure.com' }),
    ).toThrow(/\/anthropic/);
    expect(() => foundryBaseUrl({ FOUNDRY_BASE_URL: 'http://contoso.example/anthropic' })).toThrow(
      /HTTPS/,
    );
  });

  it('refuses a deployment that configures a Bedrock gateway and Foundry at once', () => {
    expect(() =>
      foundryBaseUrl({
        FOUNDRY_BASE_URL: FOUNDRY,
        BEDROCK_GATEWAY_URL: 'https://gateway.example.com',
      }),
    ).toThrow(/not both/);
  });
});

describe('Microsoft Foundry key redemption in the broker', () => {
  const ssm = { send: vi.fn() };
  const legacyBinding = { provider: 'bedrock', source: 'platform', version: 1 };

  it('leases a Bedrock-slot key as foundry-key material naming the endpoint, without value', async () => {
    ssm.send.mockResolvedValueOnce({ Parameter: { Value: KEY } });
    const result = await redeemAgentBinding({
      binding: legacyBinding,
      projectId: 'p-1',
      ssm,
      base: '/aidlc/test',
      foundryBaseUrl: FOUNDRY,
    });

    expect(result.lease.material).toEqual({ type: 'foundry-key', value: KEY, endpoint: FOUNDRY });
    expect(result).not.toHaveProperty('value');
  });

  it('leaves the key an Amazon Bedrock key without Foundry', async () => {
    ssm.send.mockResolvedValueOnce({ Parameter: { Value: KEY } });
    const result = await redeemAgentBinding({
      binding: legacyBinding,
      projectId: 'p-1',
      ssm,
      base: '/aidlc/test',
    });

    expect(result.lease.material.type).toBe('api-key');
    expect(result.value).toBe(KEY);
  });
});

describe('Microsoft Foundry key delivery', () => {
  it('delivers the key under its own name and never under the AWS name', async () => {
    const auth = await prepare({ FOUNDRY_BASE_URL: FOUNDRY });

    expect(auth.env.AIDLC_FOUNDRY_API_KEY).toBe(KEY);
    expect(auth.env.AWS_BEARER_TOKEN_BEDROCK).toBeUndefined();
    expect(auth.env.AIDLC_BEDROCK_GATEWAY_TOKEN).toBeUndefined();
    expect(auth.env.KIRO_API_KEY).toBe('ksk_kiro');
  });

  it('ignores an ambient Foundry key: only a lease supplies one', async () => {
    const auth = await prepare({ FOUNDRY_BASE_URL: FOUNDRY, AIDLC_FOUNDRY_API_KEY: 'ambient' }, [
      keyed(kiro, 'ksk_kiro'),
    ]);

    expect(auth.env.AIDLC_FOUNDRY_API_KEY).toBeUndefined();
    expect(claudeDriver.envForAuth(auth.env).CLAUDE_CODE_USE_FOUNDRY).toBeUndefined();
  });

  it('refuses a Foundry key on a runtime without the Foundry setting', async () => {
    await expect(
      prepare({ AWS_REGION: 'eu-central-1' }, [foundryKeyed(KEY)]),
    ).rejects.toMatchObject({ code: 'AGENT_AUTH_RUNTIME_UNSUPPORTED' });
  });

  it('refuses a Foundry key on a runtime configured for another Foundry endpoint', async () => {
    await expect(
      prepare({ FOUNDRY_BASE_URL: 'https://former.services.ai.azure.com/anthropic' }, [
        foundryKeyed(KEY),
      ]),
    ).rejects.toMatchObject({ code: 'AGENT_AUTH_RUNTIME_UNSUPPORTED' });
  });

  it('refuses an Amazon Bedrock key or a gateway key on a runtime configured for Foundry', async () => {
    await expect(
      prepare({ FOUNDRY_BASE_URL: FOUNDRY }, [keyed(bedrock, KEY)]),
    ).rejects.toMatchObject({ code: 'AGENT_AUTH_RUNTIME_UNSUPPORTED' });
    await expect(
      prepare({ FOUNDRY_BASE_URL: FOUNDRY }, [
        {
          binding: bedrock,
          lease: bedrockGatewayKeyLease(apiKeyLease(KEY), 'https://gateway.example.com'),
        },
      ]),
    ).rejects.toMatchObject({ code: 'AGENT_AUTH_RUNTIME_UNSUPPORTED' });
  });

  it('refuses foundry-key material bound to another provider', async () => {
    await expect(
      prepare({ FOUNDRY_BASE_URL: FOUNDRY }, [
        { binding: kiro, lease: foundryKeyLease(apiKeyLease(KEY), FOUNDRY) },
      ]),
    ).rejects.toMatchObject({ code: 'AGENT_AUTH_LEASE_INVALID' });
  });

  it('a runtime that predates Foundry refuses foundry-key material', async () => {
    const released = {
      'api-key': ({ material }) => ({ env: { AWS_BEARER_TOKEN_BEDROCK: material.value } }),
    };

    await expect(
      prepare({ FOUNDRY_BASE_URL: FOUNDRY }, [foundryKeyed(KEY)], released),
    ).rejects.toMatchObject({ code: 'AGENT_AUTH_RUNTIME_UNSUPPORTED' });
  });

  it('keeps every Foundry name out of custom MCP servers and MCP secret references', () => {
    for (const name of ['AIDLC_FOUNDRY_API_KEY', 'ANTHROPIC_FOUNDRY_API_KEY'])
      expect(CUSTOM_MCP_AUTH_ENV_SCRUB[name], name).toBe('');
    for (const name of [
      'AIDLC_FOUNDRY_API_KEY',
      'ANTHROPIC_FOUNDRY_API_KEY',
      'ANTHROPIC_FOUNDRY_AUTH_TOKEN',
      'ANTHROPIC_FOUNDRY_BASE_URL',
      'ANTHROPIC_FOUNDRY_RESOURCE',
      'CLAUDE_CODE_USE_FOUNDRY',
    ])
      expect(RESERVED_MCP_ENV_KEYS.has(name), name).toBe(true);
  });
});

describe('Microsoft Foundry CLI environments', () => {
  it('runs Claude Code in its Foundry mode with the leased key and no Bedrock variables', async () => {
    const { env } = await prepare({ FOUNDRY_BASE_URL: `${FOUNDRY}/`, BEDROCK_REGION: 'us-east-1' });

    const child = claudeDriver.envForAuth(env);

    expect(child).toMatchObject({
      CLAUDE_CODE_USE_FOUNDRY: '1',
      ANTHROPIC_FOUNDRY_BASE_URL: FOUNDRY,
      ANTHROPIC_FOUNDRY_API_KEY: KEY,
      IS_SANDBOX: '1',
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
    });
    for (const name of [
      'CLAUDE_CODE_USE_BEDROCK',
      'AWS_BEARER_TOKEN_BEDROCK',
      'ANTHROPIC_BEDROCK_BASE_URL',
      'AWS_REGION',
    ])
      expect(child[name], name).toBeUndefined();
  });

  it('pins every tier alias to a Foundry deployment, the configured ones first', async () => {
    const { env } = await prepare({
      FOUNDRY_BASE_URL: FOUNDRY,
      AIDLC_MODEL_ALIASES: '{"opus":"team-opus-prod"}',
    });

    expect(claudeDriver.envForAuth(env)).toMatchObject({
      ANTHROPIC_DEFAULT_OPUS_MODEL: 'team-opus-prod',
      ANTHROPIC_DEFAULT_SONNET_MODEL: 'claude-sonnet-4-6',
      ANTHROPIC_DEFAULT_HAIKU_MODEL: 'claude-haiku-4-5',
    });
    for (const name of Object.keys(claudeDriver.envForAuth(env)))
      expect(RESERVED_MCP_ENV_KEYS.has(name), name).toBe(true);
  });

  it('never hands the Foundry key to OpenCode, Codex or Kiro', async () => {
    const { env } = await prepare({ FOUNDRY_BASE_URL: FOUNDRY });

    for (const driver of [opencodeDriver, codexDriver, kiroDriver])
      expect(Object.values(driver.envForAuth(env)), driver.name).not.toContain(KEY);
  });

  it('keeps ambient Azure workload identity out of the CLI child environment', () => {
    const child = childEnvironment(
      {
        IDENTITY_ENDPOINT: 'http://localhost:42356/msi/token',
        IDENTITY_HEADER: 'secret-header',
        AZURE_CLIENT_ID: '00000000-0000-0000-0000-000000000000',
        AZURE_FEDERATED_TOKEN_FILE: '/var/run/secrets/token',
        CLAUDE_CODE_USE_FOUNDRY: '1',
      },
      { PATH: '/usr/bin', IDENTITY_HEADER: 'secret-header' },
    );

    expect(child.CLAUDE_CODE_USE_FOUNDRY).toBe('1');
    for (const name of [
      'IDENTITY_ENDPOINT',
      'IDENTITY_HEADER',
      'AZURE_CLIENT_ID',
      'AZURE_FEDERATED_TOKEN_FILE',
    ])
      expect(child[name], name).toBeUndefined();
  });
});

describe('Microsoft Foundry model names', () => {
  // The prepared environment of an invocation that leased a Foundry key.
  const env = { FOUNDRY_BASE_URL: FOUNDRY, AIDLC_FOUNDRY_API_KEY: KEY };

  it('resolves tier aliases to deployment names', () => {
    expect(resolveModelId('opus', { env })).toBe('claude-opus-4-6');
    expect(
      foundryModelAliases({ env: { ...env, AIDLC_MODEL_ALIASES: '{"haiku":"h-prod"}' } }),
    ).toEqual({ opus: 'claude-opus-4-6', sonnet: 'claude-sonnet-4-6', haiku: 'h-prod' });
  });

  it('turns saved Bedrock model ids into the deployment names of the same models', () => {
    expect(resolveModelId('us.anthropic.claude-sonnet-4-6', { env })).toBe('claude-sonnet-4-6');
    expect(resolveModelId('anthropic.claude-opus-4-6-v1', { env })).toBe('claude-opus-4-6');
    expect(resolveModelId('eu.anthropic.claude-haiku-4-5-20251001-v1:0', { env })).toBe(
      'claude-haiku-4-5',
    );
    expect(resolveModelId('global.anthropic.claude-sonnet-4-5', { env })).toBe('claude-sonnet-4-5');
  });

  it('passes a deployment name through unchanged', () => {
    expect(resolveModelId('team-opus-prod', { env })).toBe('team-opus-prod');
  });

  it('resolves the stage model chain to deployment names', () => {
    expect(
      resolveStageModel({
        cli: 'claude',
        cliModels: { claude: 'us.anthropic.claude-opus-4-6-v1' },
        env,
      }),
    ).toBe('claude-opus-4-6');
    expect(resolveStageModel({ cli: 'claude', env: { ...env, BEDROCK_MODEL: 'sonnet' } })).toBe(
      'claude-sonnet-4-6',
    );
  });

  it('leaves Bedrock resolution unchanged without Foundry', () => {
    expect(resolveModelId('sonnet', { env: { AWS_REGION: 'eu-central-1' } })).toBe(
      'eu.anthropic.claude-sonnet-4-6',
    );
  });

  it('keeps Bedrock ids for an invocation without a Foundry key, such as IAM mode', () => {
    // Same deployment (FOUNDRY_BASE_URL set), but this run calls Amazon Bedrock.
    const iam = { FOUNDRY_BASE_URL: FOUNDRY, BEDROCK_REGION: 'eu-central-1' };
    expect(resolveModelId('sonnet', { env: iam })).toBe('eu.anthropic.claude-sonnet-4-6');
    expect(resolveModelId('us.anthropic.claude-opus-4-6-v1', { env: iam })).toBe(
      'us.anthropic.claude-opus-4-6-v1',
    );
    expect(claudeDriver.envForAuth(iam)).toMatchObject({ CLAUDE_CODE_USE_BEDROCK: '1' });
    expect(claudeDriver.envForAuth(iam).CLAUDE_CODE_USE_FOUNDRY).toBeUndefined();
  });
});

describe('Microsoft Foundry CLI availability', () => {
  it('authenticates only Claude Code among the Bedrock CLIs', async () => {
    const auth = await prepare({ FOUNDRY_BASE_URL: FOUNDRY });

    expect(
      authenticatedClis({ installed, providers: auth.resolvedProviders, env: auth.env }),
    ).toEqual(['claude', 'kiro']);
  });

  it('reports OpenCode and Codex unavailable with the Foundry reason', async () => {
    const auth = await prepare({ FOUNDRY_BASE_URL: FOUNDRY });
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockRejectedValue(new Error('no network'));
    try {
      const result = await capabilities(
        {},
        {
          discoverInstalledClis: async () => installed,
          captureChild: async () => ({ stdout: '{"models":[]}' }),
          env: auth.env,
          authenticatedProviders: auth.resolvedProviders,
          materialTypes: auth.materialTypes,
        },
      );

      const byCli = Object.fromEntries(result.clis.map((cli) => [cli.cli, cli]));
      expect(byCli.claude.available).toBe(true);
      for (const cli of ['opencode', 'codex'])
        expect(byCli[cli]).toEqual({
          cli,
          installed: true,
          authed: true,
          available: false,
          unavailableReason: 'microsoft-foundry',
        });
      // The Codex catalogue lookup would present the key to bedrock-mantle.
      expect(fetchSpy).not.toHaveBeenCalled();
    } finally {
      fetchSpy.mockRestore();
    }
  });
});
