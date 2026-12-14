# Cloud adapters

The platform is being made to run on Microsoft Azure as well as AWS. Shared code reaches object storage and secrets through the adapters in `lambda/shared/cloud/`, so the same business logic runs on either cloud. `CLOUD_PROVIDER` selects the cloud (`aws`, the default, or `azure`).

| Adapter                 | AWS                                         | Azure                                         |
| ----------------------- | ------------------------------------------- | --------------------------------------------- |
| `cloud/object-store.js` | `createS3ObjectStore` over Amazon S3        | `createBlobObjectStore` over Blob Storage     |
| `cloud/secret-store.js` | `createSsmSecretStore` over Parameter Store | `createKeyVaultSecretStore` over Key Vault    |
| Signed URLs             | S3 presigned URLs                           | User delegation SAS                           |
| Secret names            | SSM paths as they are                       | `keyVaultSecretName(path)` + `aidlc-path` tag |

## Rules

- **Clients are injected.** Each function's composition root builds the cloud SDK client (with its managed identity on Azure) and passes it to the matching `create*` factory. Shared code imports no Azure SDK, so AWS bundles are unchanged.
- **Paths and keys stay the same.** Secrets keep their SSM-style paths (`/{project}/{env}/mcp-secrets/{VAR}`); objects keep their keys. Path builders such as `mcpSecretsBase` remain the single source of truth for the layout.
- **One contract, both clouds.** `lambda/shared/test/cloud-adapters.test.js` runs the same assertions against both implementations. Extend that suite when an adapter gains a method.

## Differences to keep in mind

- **Key Vault soft delete.** A cleared secret keeps its name until it is purged. `put()` recovers a soft-deleted secret before writing the new value, so clear-then-set works as on SSM.
- **Key Vault listing.** Key Vault cannot list by name prefix, so `list()` reads the properties of every secret in the vault (never values). Keep frequently listed families, such as MCP secrets, in their own vault.
- **Presigned POST.** S3 presigned POST policies (`content-length-range`) have no SAS equivalent. Size checks happen after upload; both attachment flows already compare the uploaded size before promotion.

## Migration status

| Call sites                               | Count | Status                                                |
| ---------------------------------------- | ----- | ----------------------------------------------------- |
| `shared/mcp-secrets-store.js`            | 1     | On the secret store; accepts an SSM client or a store |
| Other SSM and Secrets Manager call sites | 67    | Direct SDK calls                                      |
| S3 call sites (incl. presigned URLs)     | 97    | Direct SDK calls                                      |

The remaining call sites move in phase 2 of the Azure migration, one Lambda workspace at a time, each with its existing tests running against the adapter.
