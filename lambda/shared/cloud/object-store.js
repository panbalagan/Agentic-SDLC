// Object store — one interface over Amazon S3 and Azure Blob Storage.
//
// `bucket` is an S3 bucket on AWS and a Blob container on Azure; keys are the same strings on
// both, so every key layout the platform uses (`intent-attachments/…`, `yjs-documents/…`)
// carries over unchanged.
//
//   get(bucket, key)                      → { body: Buffer, contentType, etag } or null
//   getText(bucket, key)                  → string or null
//   put(bucket, key, body, { contentType, metadata })
//   head(bucket, key)                     → { size, contentType, etag, lastModified } or null
//   delete(bucket, key)                   → removes the current object; missing is not an error
//   list(bucket, prefix)                  → [{ key, size }] for every object under prefix
//   signedGetUrl(bucket, key, { expiresInSeconds })
//   signedPutUrl(bucket, key, { expiresInSeconds, contentType })
//
// Signed URLs: S3 presigned URLs on AWS, user delegation SAS on Azure. A presigned POST with a
// size condition (createPresignedPost) has no SAS equivalent, so on Azure the size check moves
// after the upload. Both attachment flows already compare the uploaded size before promoting
// a staged object (intents/index.js, discussions/attachments.js).

const streamToBuffer = async (stream) => {
  if (!stream) return Buffer.alloc(0);
  if (Buffer.isBuffer(stream)) return stream;
  if (typeof stream.transformToByteArray === 'function')
    return Buffer.from(await stream.transformToByteArray());
  const chunks = [];
  for await (const chunk of stream)
    chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
  return Buffer.concat(chunks);
};

const isNotFound = (error) =>
  error?.name === 'NoSuchKey' ||
  error?.name === 'NotFound' ||
  error?.$metadata?.httpStatusCode === 404 ||
  error?.statusCode === 404 ||
  error?.code === 'BlobNotFound';

const seconds = (value, fallback) => {
  const n = Number(value ?? fallback);
  if (!Number.isInteger(n) || n <= 0 || n > 7 * 24 * 3600)
    throw new Error('expiresInSeconds must be a whole number of seconds up to 7 days');
  return n;
};

// ── AWS: Amazon S3 ──
// `commands` are the @aws-sdk/client-s3 command classes and `getSignedUrl` the
// @aws-sdk/s3-request-presigner function, passed in with the client.
export const createS3ObjectStore = ({ s3, commands, getSignedUrl }) => {
  const {
    GetObjectCommand,
    PutObjectCommand,
    HeadObjectCommand,
    DeleteObjectCommand,
    ListObjectsV2Command,
  } = commands;
  return Object.freeze({
    provider: 'aws',
    async get(bucket, key) {
      try {
        const res = await s3.send(new GetObjectCommand({ Bucket: bucket, Key: key }));
        return {
          body: await streamToBuffer(res.Body),
          contentType: res.ContentType ?? null,
          etag: res.ETag ?? null,
        };
      } catch (error) {
        if (isNotFound(error)) return null;
        throw error;
      }
    },
    async getText(bucket, key) {
      const object = await this.get(bucket, key);
      return object ? object.body.toString('utf8') : null;
    },
    async put(bucket, key, body, { contentType, metadata } = {}) {
      await s3.send(
        new PutObjectCommand({
          Bucket: bucket,
          Key: key,
          Body: body,
          ...(contentType ? { ContentType: contentType } : {}),
          ...(metadata ? { Metadata: metadata } : {}),
        }),
      );
    },
    async head(bucket, key) {
      try {
        const res = await s3.send(new HeadObjectCommand({ Bucket: bucket, Key: key }));
        return {
          size: res.ContentLength ?? 0,
          contentType: res.ContentType ?? null,
          etag: res.ETag ?? null,
          lastModified: res.LastModified ?? null,
        };
      } catch (error) {
        if (isNotFound(error)) return null;
        throw error;
      }
    },
    async delete(bucket, key) {
      await s3.send(new DeleteObjectCommand({ Bucket: bucket, Key: key }));
    },
    async list(bucket, prefix) {
      const objects = [];
      let token;
      do {
        const res = await s3.send(
          new ListObjectsV2Command({ Bucket: bucket, Prefix: prefix, ContinuationToken: token }),
        );
        for (const o of res.Contents ?? []) objects.push({ key: o.Key, size: o.Size ?? 0 });
        token = res.IsTruncated ? res.NextContinuationToken : undefined;
      } while (token);
      return objects;
    },
    signedGetUrl(bucket, key, { expiresInSeconds } = {}) {
      return getSignedUrl(s3, new GetObjectCommand({ Bucket: bucket, Key: key }), {
        expiresIn: seconds(expiresInSeconds, 900),
      });
    },
    signedPutUrl(bucket, key, { expiresInSeconds, contentType } = {}) {
      return getSignedUrl(
        s3,
        new PutObjectCommand({
          Bucket: bucket,
          Key: key,
          ...(contentType ? { ContentType: contentType } : {}),
        }),
        { expiresIn: seconds(expiresInSeconds, 900) },
      );
    },
  });
};

// ── Azure: Blob Storage ──
// `blobServiceClient` is an @azure/storage-blob BlobServiceClient authenticated with the
// function's managed identity. `signUrl({ container, key, permissions, startsOn, expiresOn,
// contentType })` returns a user delegation SAS URL; the composition root builds it from
// getUserDelegationKey + generateBlobSASQueryParameters so this module imports no SDK.
export const createBlobObjectStore = ({ blobServiceClient, signUrl, now = () => new Date() }) => {
  const blob = (bucket, key) =>
    blobServiceClient.getContainerClient(bucket).getBlockBlobClient(key);
  const window = (expiresInSeconds) => {
    const start = now();
    // Five minutes of clock skew allowance, as Azure recommends for SAS start times.
    return {
      startsOn: new Date(start.getTime() - 5 * 60 * 1000),
      expiresOn: new Date(start.getTime() + seconds(expiresInSeconds, 900) * 1000),
    };
  };
  return Object.freeze({
    provider: 'azure',
    async get(bucket, key) {
      try {
        const res = await blob(bucket, key).download();
        return {
          body: await streamToBuffer(res.readableStreamBody),
          contentType: res.contentType ?? null,
          etag: res.etag ?? null,
        };
      } catch (error) {
        if (isNotFound(error)) return null;
        throw error;
      }
    },
    async getText(bucket, key) {
      const object = await this.get(bucket, key);
      return object ? object.body.toString('utf8') : null;
    },
    async put(bucket, key, body, { contentType, metadata } = {}) {
      const data = typeof body === 'string' ? Buffer.from(body) : body;
      await blob(bucket, key).upload(data, data.length, {
        ...(contentType ? { blobHTTPHeaders: { blobContentType: contentType } } : {}),
        ...(metadata ? { metadata } : {}),
      });
    },
    async head(bucket, key) {
      try {
        const res = await blob(bucket, key).getProperties();
        return {
          size: res.contentLength ?? 0,
          contentType: res.contentType ?? null,
          etag: res.etag ?? null,
          lastModified: res.lastModified ?? null,
        };
      } catch (error) {
        if (isNotFound(error)) return null;
        throw error;
      }
    },
    async delete(bucket, key) {
      await blob(bucket, key).deleteIfExists();
    },
    async list(bucket, prefix) {
      const objects = [];
      for await (const item of blobServiceClient
        .getContainerClient(bucket)
        .listBlobsFlat({ prefix })) {
        objects.push({ key: item.name, size: item.properties?.contentLength ?? 0 });
      }
      return objects;
    },
    signedGetUrl(bucket, key, { expiresInSeconds } = {}) {
      return signUrl({ container: bucket, key, permissions: 'r', ...window(expiresInSeconds) });
    },
    signedPutUrl(bucket, key, { expiresInSeconds, contentType } = {}) {
      return signUrl({
        container: bucket,
        key,
        permissions: 'cw',
        contentType,
        ...window(expiresInSeconds),
      });
    },
  });
};
