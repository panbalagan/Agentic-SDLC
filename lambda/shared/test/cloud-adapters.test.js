// The cloud adapter seam (shared/cloud): one contract, run against the AWS adapters (with the
// real SDK command classes and a mocked client) and the Azure adapters (with in-memory fakes
// of the Azure SDK surface they use). The same assertions hold on both clouds.
import { describe, it, expect, beforeEach } from 'vitest';
import { mockClient } from 'aws-sdk-client-mock';
import {
  SSMClient,
  GetParameterCommand,
  PutParameterCommand,
  DeleteParameterCommand,
  GetParametersByPathCommand,
} from '@aws-sdk/client-ssm';
import {
  S3Client,
  GetObjectCommand,
  PutObjectCommand,
  HeadObjectCommand,
  DeleteObjectCommand,
  ListObjectsV2Command,
} from '@aws-sdk/client-s3';
import { cloudProvider, onAzure } from '../cloud/provider.js';
import {
  createKeyVaultSecretStore,
  createSsmSecretStore,
  keyVaultSecretName,
} from '../cloud/secret-store.js';
import { createBlobObjectStore, createS3ObjectStore } from '../cloud/object-store.js';
import { listMcpSecrets, putMcpSecrets } from '../mcp-secrets-store.js';

const SSM_COMMANDS = {
  GetParameterCommand,
  PutParameterCommand,
  DeleteParameterCommand,
  GetParametersByPathCommand,
};
const S3_COMMANDS = {
  GetObjectCommand,
  PutObjectCommand,
  HeadObjectCommand,
  DeleteObjectCommand,
  ListObjectsV2Command,
};

const notFound = (name) => Object.assign(new Error(name), { name });
const azureNotFound = () =>
  Object.assign(new Error('not found'), { statusCode: 404, code: 'SecretNotFound' });

// ── In-memory backends ──

// SSM: a Map behind the mocked client, so the AWS adapter runs its real request shapes.
const ssmBackend = () => {
  const params = new Map();
  const mock = mockClient(SSMClient);
  mock.on(GetParameterCommand).callsFake(({ Name }) => {
    if (!params.has(Name)) throw notFound('ParameterNotFound');
    return { Parameter: { Name, Value: params.get(Name) } };
  });
  mock.on(PutParameterCommand).callsFake(({ Name, Value, Type, Overwrite }) => {
    expect(Type).toBe('SecureString');
    expect(Overwrite).toBe(true);
    params.set(Name, Value);
    return {};
  });
  mock.on(DeleteParameterCommand).callsFake(({ Name }) => {
    if (!params.delete(Name)) throw notFound('ParameterNotFound');
    return {};
  });
  mock.on(GetParametersByPathCommand).callsFake(({ Path, Recursive, WithDecryption }) => {
    expect(WithDecryption).toBe(false);
    const base = `${Path}/`;
    return {
      Parameters: [...params.keys()]
        .filter((n) => n.startsWith(base) && (Recursive || !n.slice(base.length).includes('/')))
        .map((Name) => ({ Name })),
    };
  });
  return { client: new SSMClient({ region: 'us-east-1' }), params, restore: () => mock.restore() };
};

// Key Vault: getSecret / setSecret / beginDeleteSecret / beginRecoverDeletedSecret /
// listPropertiesOfSecrets with soft-delete, like the service.
const keyVaultBackend = () => {
  const live = new Map();
  const deleted = new Map();
  const poller = (fn) => ({ pollUntilDone: async () => fn() });
  const client = {
    async getSecret(name) {
      if (!live.has(name)) throw azureNotFound();
      return { name, value: live.get(name).value };
    },
    async setSecret(name, value, { tags } = {}) {
      expect(name).toMatch(/^[A-Za-z0-9-]{1,127}$/);
      if (deleted.has(name))
        throw Object.assign(new Error('deleted but recoverable'), { statusCode: 409 });
      live.set(name, { value, tags });
      return { name, value };
    },
    async beginDeleteSecret(name) {
      if (!live.has(name)) throw azureNotFound();
      deleted.set(name, live.get(name));
      live.delete(name);
      return poller(() => {});
    },
    async beginRecoverDeletedSecret(name) {
      live.set(name, deleted.get(name));
      deleted.delete(name);
      return poller(() => {});
    },
    async *listPropertiesOfSecrets() {
      for (const [name, { tags }] of live) yield { name, enabled: true, tags };
    },
  };
  return { client, live, restore: () => {} };
};

// S3: a Map behind the mocked client.
const s3Backend = () => {
  const objects = new Map();
  const id = (b, k) => `${b}/${k}`;
  const mock = mockClient(S3Client);
  mock.on(GetObjectCommand).callsFake(({ Bucket, Key }) => {
    const o = objects.get(id(Bucket, Key));
    if (!o) throw notFound('NoSuchKey');
    return { Body: Buffer.from(o.body), ContentType: o.contentType, ETag: '"e1"' };
  });
  mock.on(PutObjectCommand).callsFake(({ Bucket, Key, Body, ContentType }) => {
    objects.set(id(Bucket, Key), { body: Buffer.from(Body), contentType: ContentType });
    return {};
  });
  mock.on(HeadObjectCommand).callsFake(({ Bucket, Key }) => {
    const o = objects.get(id(Bucket, Key));
    if (!o) throw notFound('NotFound');
    return { ContentLength: o.body.length, ContentType: o.contentType, ETag: '"e1"' };
  });
  mock.on(DeleteObjectCommand).callsFake(({ Bucket, Key }) => {
    objects.delete(id(Bucket, Key));
    return {};
  });
  mock.on(ListObjectsV2Command).callsFake(({ Bucket, Prefix }) => ({
    Contents: [...objects.entries()]
      .filter(([k]) => k.startsWith(id(Bucket, Prefix)))
      .map(([k, o]) => ({ Key: k.slice(Bucket.length + 1), Size: o.body.length })),
    IsTruncated: false,
  }));
  const getSignedUrl = async (_client, command, { expiresIn }) =>
    `https://${command.input.Bucket}.s3.amazonaws.com/${command.input.Key}?X-Amz-Expires=${expiresIn}`;
  return {
    store: createS3ObjectStore({
      s3: new S3Client({ region: 'us-east-1' }),
      commands: S3_COMMANDS,
      getSignedUrl,
    }),
    restore: () => mock.restore(),
  };
};

// Blob: getContainerClient(...).getBlockBlobClient(...) / listBlobsFlat with a Map.
const blobBackend = () => {
  const objects = new Map();
  const signed = [];
  const blobServiceClient = {
    getContainerClient: (container) => ({
      getBlockBlobClient: (key) => {
        const id = `${container}/${key}`;
        return {
          async download() {
            const o = objects.get(id);
            if (!o) throw Object.assign(new Error('missing'), { statusCode: 404 });
            return {
              readableStreamBody: (async function* () {
                yield o.body;
              })(),
              contentType: o.contentType,
              etag: '"e1"',
            };
          },
          async upload(data, length, options = {}) {
            expect(length).toBe(data.length);
            objects.set(id, {
              body: Buffer.from(data),
              contentType: options.blobHTTPHeaders?.blobContentType,
            });
          },
          async getProperties() {
            const o = objects.get(id);
            if (!o) throw Object.assign(new Error('missing'), { statusCode: 404 });
            return { contentLength: o.body.length, contentType: o.contentType, etag: '"e1"' };
          },
          async deleteIfExists() {
            objects.delete(id);
          },
        };
      },
      async *listBlobsFlat({ prefix }) {
        for (const [k, o] of objects)
          if (k.startsWith(`${container}/${prefix}`))
            yield {
              name: k.slice(container.length + 1),
              properties: { contentLength: o.body.length },
            };
      },
    }),
  };
  const signUrl = async (request) => {
    signed.push(request);
    return `https://acct.blob.core.windows.net/${request.container}/${request.key}?sp=${request.permissions}`;
  };
  const now = () => new Date('2026-12-12T12:00:00Z');
  return {
    store: createBlobObjectStore({ blobServiceClient, signUrl, now }),
    signed,
    restore: () => {},
  };
};

describe('cloud provider selection', () => {
  it('defaults to AWS and accepts azure in any case', () => {
    expect(cloudProvider({})).toBe('aws');
    expect(cloudProvider({ CLOUD_PROVIDER: ' Azure ' })).toBe('azure');
    expect(onAzure({ CLOUD_PROVIDER: 'azure' })).toBe(true);
  });

  it('refuses an unknown provider instead of falling back to AWS', () => {
    expect(() => cloudProvider({ CLOUD_PROVIDER: 'gcp' })).toThrow(/aws, azure/);
  });
});

describe('Key Vault secret names', () => {
  it('maps simple paths readably', () => {
    expect(keyVaultSecretName('/aidlc/prod/git-token/u-1')).toBe('aidlc--prod--git-token--u-1');
  });

  it('gives paths that sanitize alike different names', () => {
    const names = [
      '/a/mcp-secrets/API_KEY',
      '/a/mcp-secrets/API.KEY',
      '/a/mcp-secrets/API-KEY',
    ].map(keyVaultSecretName);
    expect(new Set(names).size).toBe(3);
    for (const name of names) expect(name).toMatch(/^[A-Za-z0-9-]{1,127}$/);
  });

  it('keeps long paths within the 127-character limit', () => {
    const name = keyVaultSecretName(`/aidlc/${'x'.repeat(300)}/VAR`);
    expect(name.length).toBeLessThanOrEqual(127);
    expect(name).toMatch(/-h[0-9a-f]{16}$/);
  });
});

describe.each([
  [
    'SSM Parameter Store',
    () => {
      const b = ssmBackend();
      return { ...b, store: createSsmSecretStore({ ssm: b.client, commands: SSM_COMMANDS }) };
    },
  ],
  [
    'Azure Key Vault',
    () => {
      const b = keyVaultBackend();
      return { ...b, store: createKeyVaultSecretStore({ secretClient: b.client }) };
    },
  ],
])('secret store contract: %s', (_name, make) => {
  let backend;
  beforeEach(() => {
    backend?.restore();
    backend = make();
  });

  it('reads back what it stores and reports missing secrets as null', async () => {
    const { store } = backend;
    expect(await store.get('/aidlc/dev/mcp-secrets/TOKEN')).toBeNull();
    await store.put('/aidlc/dev/mcp-secrets/TOKEN', 's3cr3t');
    expect(await store.get('/aidlc/dev/mcp-secrets/TOKEN')).toBe('s3cr3t');
    await store.put('/aidlc/dev/mcp-secrets/TOKEN', 'rotated');
    expect(await store.get('/aidlc/dev/mcp-secrets/TOKEN')).toBe('rotated');
  });

  it('deletes idempotently and can set a cleared secret again', async () => {
    const { store } = backend;
    await store.put('/aidlc/dev/mcp-secrets/TOKEN', 'one');
    await store.delete('/aidlc/dev/mcp-secrets/TOKEN');
    await store.delete('/aidlc/dev/mcp-secrets/TOKEN');
    expect(await store.get('/aidlc/dev/mcp-secrets/TOKEN')).toBeNull();
    await store.put('/aidlc/dev/mcp-secrets/TOKEN', 'two');
    expect(await store.get('/aidlc/dev/mcp-secrets/TOKEN')).toBe('two');
  });

  it('lists one level under a prefix without reading values', async () => {
    const { store } = backend;
    await store.put('/aidlc/dev/mcp-secrets/A_TOKEN', '1');
    await store.put('/aidlc/dev/mcp-secrets/B_TOKEN', '2');
    await store.put('/aidlc/dev/projects/p1/mcp-secrets/C_TOKEN', '3');
    await store.put('/aidlc/dev/mcp-secrets/nested/D_TOKEN', '4');
    expect((await store.list('/aidlc/dev/mcp-secrets')).toSorted()).toEqual([
      '/aidlc/dev/mcp-secrets/A_TOKEN',
      '/aidlc/dev/mcp-secrets/B_TOKEN',
    ]);
  });

  it('runs the MCP secret store unchanged on top of it', async () => {
    const { store } = backend;
    const scope = { base: '/aidlc/dev', projectId: 'p1' };
    const result = await putMcpSecrets(store, {
      ...scope,
      secrets: { API_TOKEN: 'abc', OLD_TOKEN: '', 'bad name': 'x' },
    });
    expect(result).toEqual({
      written: ['API_TOKEN'],
      cleared: ['OLD_TOKEN'],
      errors: ['bad name: invalid variable name'],
    });
    expect(await listMcpSecrets(store, scope)).toEqual({ set: { API_TOKEN: true } });
    expect(await store.get('/aidlc/dev/projects/p1/mcp-secrets/API_TOKEN')).toBe('abc');
  });
});

describe('MCP secret store with a plain SSM client (existing callers)', () => {
  it('keeps working when handed an SSM client', async () => {
    const backend = ssmBackend();
    try {
      const scope = { base: '/aidlc/dev' };
      await putMcpSecrets(backend.client, { ...scope, secrets: { API_TOKEN: 'abc' } });
      expect(backend.params.get('/aidlc/dev/mcp-secrets/API_TOKEN')).toBe('abc');
      expect(await listMcpSecrets(backend.client, scope)).toEqual({ set: { API_TOKEN: true } });
    } finally {
      backend.restore();
    }
  });
});

describe.each([
  ['Amazon S3', s3Backend],
  ['Azure Blob Storage', blobBackend],
])('object store contract: %s', (_name, make) => {
  let backend;
  beforeEach(() => {
    backend?.restore();
    backend = make();
  });

  it('round-trips bytes and content type, and reports missing objects as null', async () => {
    const { store } = backend;
    expect(await store.get('artifacts', 'intent-attachments/i1/a.md')).toBeNull();
    expect(await store.head('artifacts', 'intent-attachments/i1/a.md')).toBeNull();
    await store.put('artifacts', 'intent-attachments/i1/a.md', '# Hello', {
      contentType: 'text/markdown',
    });
    expect(await store.getText('artifacts', 'intent-attachments/i1/a.md')).toBe('# Hello');
    expect(await store.head('artifacts', 'intent-attachments/i1/a.md')).toMatchObject({
      size: 7,
      contentType: 'text/markdown',
    });
  });

  it('lists by prefix and deletes idempotently', async () => {
    const { store } = backend;
    await store.put('artifacts', 'yjs-documents/d1', Buffer.from([1, 2, 3]));
    await store.put('artifacts', 'yjs-documents/d2', Buffer.from([4]));
    await store.put('artifacts', 'other/x', Buffer.from([5]));
    expect(
      (await store.list('artifacts', 'yjs-documents/')).toSorted((a, b) =>
        a.key.localeCompare(b.key),
      ),
    ).toEqual([
      { key: 'yjs-documents/d1', size: 3 },
      { key: 'yjs-documents/d2', size: 1 },
    ]);
    await store.delete('artifacts', 'yjs-documents/d1');
    await store.delete('artifacts', 'yjs-documents/d1');
    expect(await store.get('artifacts', 'yjs-documents/d1')).toBeNull();
  });

  it('signs read and write URLs and refuses unbounded lifetimes', async () => {
    const { store } = backend;
    expect(await store.signedGetUrl('artifacts', 'a/b.txt', { expiresInSeconds: 60 })).toMatch(
      /^https:\/\//,
    );
    expect(await store.signedPutUrl('artifacts', 'a/b.txt', { contentType: 'text/plain' })).toMatch(
      /^https:\/\//,
    );
    expect(() => store.signedGetUrl('artifacts', 'a/b.txt', { expiresInSeconds: 0 })).toThrow();
    expect(() =>
      store.signedGetUrl('artifacts', 'a/b.txt', { expiresInSeconds: 8 * 24 * 3600 }),
    ).toThrow();
  });
});

describe('Blob SAS requests', () => {
  it('asks for read-only or create/write SAS with a skew-tolerant window', async () => {
    const backend = blobBackend();
    await backend.store.signedGetUrl('artifacts', 'k', { expiresInSeconds: 600 });
    await backend.store.signedPutUrl('artifacts', 'k', { contentType: 'image/png' });
    const [read, write] = backend.signed;
    expect(read).toMatchObject({ container: 'artifacts', key: 'k', permissions: 'r' });
    expect(read.startsOn.toISOString()).toBe('2026-12-12T11:55:00.000Z');
    expect(read.expiresOn.toISOString()).toBe('2026-12-12T12:10:00.000Z');
    expect(write).toMatchObject({ permissions: 'cw', contentType: 'image/png' });
  });
});
