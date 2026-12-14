// Secret store — one interface over SSM Parameter Store (AWS) and Azure Key Vault.
//
// Secrets are addressed by the SSM-style path the platform already uses
// (`/{project}/{env}/mcp-secrets/{VAR}`), so path builders such as mcpSecretsBase stay the
// single source of truth for the layout on both clouds.
//
//   get(path)          → value, or null when it does not exist
//   put(path, value)   → stores a secret value, replacing any previous one
//   delete(path)       → removes it; a missing secret is not an error
//   list(prefix)       → the paths stored directly under `prefix` (one level), values never read
//
// Key Vault names allow only letters, digits and dashes (max 127). keyVaultSecretName maps a
// path to a deterministic, collision-free name, and every secret carries its original path in
// the `aidlc-path` tag, which list() reads back.

import { createHash } from 'node:crypto';

const PATH_TAG = 'aidlc-path';
const MAX_NAME = 127;

const isNotFound = (error) =>
  error?.name === 'ParameterNotFound' ||
  error?.statusCode === 404 ||
  error?.code === 'SecretNotFound';

// `/aidlc/prod/mcp-secrets/API_TOKEN` → `aidlc--prod--mcp-secrets--API-TOKEN-h<hash>`.
// A path made only of letters, digits, single dashes and slashes maps readably and reversibly
// (`/` → `--`). Any other path keeps a readable prefix and gets a hash of the full path, so two
// paths that sanitize alike (`A_B`, `A.B`, `A-B`) never share a name.
export const keyVaultSecretName = (path) => {
  const trimmed = String(path ?? '').replace(/^\/+|\/+$/g, '');
  if (!trimmed) throw new Error('Secret path is required');
  const simple = /^[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*(?:\/[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*)*$/;
  const readable = trimmed.replaceAll('/', '--');
  if (simple.test(trimmed) && readable.length <= MAX_NAME) return readable;
  const hash = createHash('sha256').update(trimmed).digest('hex').slice(0, 16);
  const prefix = trimmed
    .replaceAll('/', '--')
    .replace(/[^A-Za-z0-9-]+/g, '-')
    .slice(0, MAX_NAME - hash.length - 2)
    .replace(/-+$/, '');
  return `${prefix}-h${hash}`;
};

// True for a path exactly one level under `prefix`, like a non-recursive SSM path query.
const directlyUnder = (path, prefix) => {
  const base = `${String(prefix).replace(/\/+$/, '')}/`;
  return (
    path.startsWith(base) && path.length > base.length && !path.slice(base.length).includes('/')
  );
};

// ── AWS: SSM Parameter Store ──
// `commands` are the @aws-sdk/client-ssm command classes, passed in like the SSM client so
// this module imports no SDK itself.
export const createSsmSecretStore = ({ ssm, commands }) => {
  const {
    GetParameterCommand,
    PutParameterCommand,
    DeleteParameterCommand,
    GetParametersByPathCommand,
  } = commands;
  return Object.freeze({
    provider: 'aws',
    async get(path) {
      try {
        const res = await ssm.send(new GetParameterCommand({ Name: path, WithDecryption: true }));
        return res.Parameter?.Value ?? null;
      } catch (error) {
        if (isNotFound(error)) return null;
        throw error;
      }
    },
    async put(path, value) {
      await ssm.send(
        new PutParameterCommand({
          Name: path,
          Value: value,
          Type: 'SecureString',
          Overwrite: true,
        }),
      );
    },
    async delete(path) {
      try {
        await ssm.send(new DeleteParameterCommand({ Name: path }));
      } catch (error) {
        if (!isNotFound(error)) throw error;
      }
    },
    async list(prefix) {
      const base = String(prefix).replace(/\/+$/, '');
      const paths = [];
      let token;
      do {
        const res = await ssm.send(
          new GetParametersByPathCommand({
            Path: base,
            Recursive: false,
            WithDecryption: false,
            MaxResults: 10,
            NextToken: token,
          }),
        );
        for (const p of res.Parameters ?? []) if (p.Name) paths.push(p.Name);
        token = res.NextToken;
      } while (token);
      return paths;
    },
  });
};

// ── Azure: Key Vault ──
// `secretClient` is an @azure/keyvault-secrets SecretClient (or anything with the same
// getSecret / setSecret / beginDeleteSecret / beginRecoverDeletedSecret /
// listPropertiesOfSecrets surface).
export const createKeyVaultSecretStore = ({ secretClient }) =>
  Object.freeze({
    provider: 'azure',
    async get(path) {
      try {
        const secret = await secretClient.getSecret(keyVaultSecretName(path));
        return secret?.value ?? null;
      } catch (error) {
        if (isNotFound(error)) return null;
        throw error;
      }
    },
    // Key Vault soft-deletes, and a soft-deleted name refuses setSecret with 409 until it is
    // recovered or purged. Setting a secret again after clearing it is an ordinary flow here
    // (clear an MCP secret, set it later), so put() recovers the deleted secret and then writes
    // the new value as its next version. Purging would need purge rights the platform does not
    // hold and is impossible with purge protection on.
    async put(path, value) {
      const name = keyVaultSecretName(path);
      const options = { tags: { [PATH_TAG]: String(path) } };
      try {
        await secretClient.setSecret(name, value, options);
      } catch (error) {
        if (error?.statusCode !== 409) throw error;
        const poller = await secretClient.beginRecoverDeletedSecret(name);
        await poller?.pollUntilDone?.();
        await secretClient.setSecret(name, value, options);
      }
    },
    async delete(path) {
      try {
        const poller = await secretClient.beginDeleteSecret(keyVaultSecretName(path));
        await poller?.pollUntilDone?.();
      } catch (error) {
        if (!isNotFound(error)) throw error;
      }
    },
    // Key Vault cannot list by name prefix, so this reads every secret's properties (never a
    // value). Keep families that are listed often, such as MCP secrets, in their own vault.
    async list(prefix) {
      const paths = [];
      for await (const properties of secretClient.listPropertiesOfSecrets()) {
        const path = properties?.tags?.[PATH_TAG];
        if (properties?.enabled !== false && path && directlyUnder(path, prefix)) paths.push(path);
      }
      return paths;
    },
  });
