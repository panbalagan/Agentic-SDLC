# AI-DLC on Microsoft Azure — infrastructure (phase 1)

This Terraform stack provisions the Azure foundation for the AI-DLC platform. It is the Azure counterpart of [`../terraform`](../terraform), which stays the deployment for AWS. It creates the infrastructure only: application code moves over in phases 2–4 of the migration design. Until then the function apps are empty, and the Yjs app and the agent session pool run placeholder images.

## What it creates

| Module          | Azure resources                                                                                                                                   | Replaces on AWS                                  |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------ |
| `network`       | VNet; Container Apps, per-function and private endpoint subnets; NAT gateway; private DNS zones                                                   | VPC, subnets, NAT gateway, VPC endpoints         |
| `observability` | Log Analytics workspace, Application Insights                                                                                                     | CloudWatch logs and alarms                       |
| `identity`      | One managed identity per workload; Entra ID app with the platform's app roles and API scope                                                       | IAM roles, Cognito                               |
| `data`          | Cosmos DB for NoSQL (19 containers), Cosmos DB for Apache Gremlin, Blob Storage, two Key Vaults, ES256 grant key, private endpoints               | DynamoDB, Neptune, S3, SSM, Secrets Manager, KMS |
| `compute`       | Container Registry, Container Apps environment, Yjs app, agent session pool, four Flex Consumption function apps, optional Durable Task Scheduler | ECR, ECS Fargate, AgentCore runtime, Lambda      |
| `realtime`      | Web PubSub with the `events` hub                                                                                                                  | API Gateway WebSocket                            |
| `edge`          | Front Door Premium with WAF, one endpoint routing `/`, `/api/*`, `/client/*`, `/yjs/*`                                                            | CloudFront, WAF                                  |
| `rbac.tf`       | Least-privilege role assignments for every identity                                                                                               | IAM policies                                     |

The agents' identity gets `AcrPull` and nothing else. Agent runs reach data only through the broker function's engine-data and credential endpoints, which is the upstream "engine-data" profile, mandatory on Azure.

## Deploy

Prerequisites:

- Terraform 1.9 or later and the Azure CLI, signed in with `az login`.
- Owner or User Access Administrator on the subscription, for the role assignments.
- Permission to create app registrations in Entra ID, or `create_entra_app = false`.
- A region that offers Container Apps dynamic sessions with custom containers, and Claude models in Microsoft Foundry if you use them.

```bash
cd terraform-azure
cp environments/dev.tfvars.example environments/dev.tfvars   # fill in
terraform init
terraform plan  -var-file=environments/dev.tfvars -out=dev.plan
terraform apply dev.plan
```

`deployer_ip_ranges` must contain the public IP of the machine that runs Terraform. Key Vault and the data storage account deny other public traffic, and Terraform writes the grant key, the graph key and the blob containers through their data planes.

After the first apply:

1. Assign the `platform-admin` app role to an Entra group in **Enterprise applications → aidlc-…-ai-dlc → Users and groups**.
2. Push the agent runtime and Yjs images to the registry output as `container_registry`, then set `agent_runtime_image` and `yjs_image`.
3. Save the Microsoft Foundry API key through the platform's agent credential settings (phase 2), never in Terraform.

## Validation status

- `terraform fmt` passes. A reference check also passes: every variable, local, module input, module output and resource reference resolves.
- `terraform validate` against the provider schemas runs in CI (`.github/workflows/terraform-azure.yml`). It could not run where this stack was written, because that environment had no access to the provider registry. Run it, or `terraform plan`, before the first apply.
- Two resources use preview ARM APIs through `azapi` with schema validation off: `Microsoft.App/sessionPools` and `Microsoft.DurableTask/schedulers`. Check the API versions in `session_pool_api_version` and `durable_task_scheduler_api_version` against your subscription:

  ```bash
  az provider show -n Microsoft.App --query "resourceTypes[?resourceType=='sessionPools'].apiVersions"
  az provider show -n Microsoft.DurableTask --query "resourceTypes[?resourceType=='schedulers'].apiVersions"
  ```

## Known gaps, by migration phase

| Gap                                                                              | Phase |
| -------------------------------------------------------------------------------- | ----- |
| Function code, handler adapter and deployment packaging                          | 2     |
| Web PubSub event handler (`web_pubsub_event_handler_url`) and negotiate function | 2     |
| Origins check the `X-Azure-FDID` header (output `front_door_id`)                 | 2     |
| ACR Tasks for managed environment images, Defender for Containers scanning       | 3     |
| Easy Auth (Entra) on the broker function for calls from the session pool         | 3     |
| Azure Files for native workspace storage                                         | 3     |
| Provisioned autoscale throughput and multi-region Cosmos DB for production       | 5     |
| Remote state backend (Storage account with a state container)                    | 5     |
