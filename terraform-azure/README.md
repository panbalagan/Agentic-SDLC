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

That keeps Terraform state on your machine. To share state through a storage account instead, as the sandbox workflow does, initialize with a backend:

```bash
printf 'terraform {\n  backend "azurerm" {}\n}\n' > backend.tf   # git-ignored
terraform init \
  -backend-config="resource_group_name=<state resource group>" \
  -backend-config="storage_account_name=<state storage account>" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=dev.tfstate" \
  -backend-config="use_azuread_auth=true"
```

`deployer_ip_ranges` must contain the public IP of the machine that runs Terraform. Key Vault and the data storage account deny other public traffic, and Terraform writes the grant key, the graph key and the blob containers through their data planes.

After the first apply:

1. Assign the `platform-admin` app role to an Entra group in **Enterprise applications → aidlc-…-ai-dlc → Users and groups**.
2. Push the agent runtime and Yjs images to the registry output as `container_registry`, then set `agent_runtime_image` and `yjs_image`.
3. Save the Microsoft Foundry API key through the platform's agent credential settings (phase 2), never in Terraform.

## Sandbox deployments from GitHub Actions

The **Azure Sandbox** workflow (`.github/workflows/azure-sandbox.yml`) deploys this stack with `sandbox = true` into a test subscription, so the Azure services can be tried for little money and removed again.

Sandbox mode leaves out Front Door, whose base fee is the largest idle cost, and calls the function apps and the Yjs app on their own URLs (output `function_apps`, `yjs_url`). It also uses Web PubSub Free and Container Registry Basic, scales the Yjs app to zero, and leaves out the dedicated workload profile, whose plan management fee is charged by the hour. Key Vault and data storage accept public networks so that CI runners can write to them; they still require Entra ID, and shared keys stay disabled. Never put real data in a sandbox.

**One-time setup** (about five minutes). Run this in [Azure Cloud Shell](https://shell.azure.com) (Bash) or anywhere with the Azure CLI, signed in as someone who can create app registrations and assign Owner on the subscription:

```bash
git clone https://github.com/panbalagan/Agentic-SDLC.git && cd Agentic-SDLC
git checkout azure/phase-1
terraform-azure/bootstrap/sandbox-setup.sh <subscription-id> <region> panbalagan/Agentic-SDLC
```

The script registers the resource providers, creates a state storage account, and creates an Entra app that GitHub Actions signs in as through OpenID Connect. That app is trusted only for jobs in the repository's `azure-sandbox` environment and holds no client secret. The script grants it Owner on the subscription, because Terraform creates role assignments. It warns if the region lacks session pools or Flex Consumption. Last, it sets the repository variables the workflow reads (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_LOCATION`, `AZURE_STATE_RESOURCE_GROUP`, `AZURE_STATE_STORAGE_ACCOUNT`) when the GitHub CLI is signed in, and prints them otherwise.

**Run it.** In **Actions → Azure Sandbox → Run workflow**, pick `plan`, then `apply`. The job summary shows the plan and, after apply, the outputs. Pick `destroy` when you are done. To require an approval before each run, add reviewers to the `azure-sandbox` environment in **Settings → Environments**.

**Cost.** With nothing running, a sandbox still pays by the hour for its NAT gateway and five private endpoints. Agent sessions run on dedicated E16 instances (16 vCPU, 128 GiB) that are billed while any session is active or kept ready, and an idle session lives until `agent_sessions.cooldown_seconds` (one hour by default) runs out. Destroy the sandbox at the end of each test day. A Visual Studio subscription stops its resources when the monthly credit runs out instead of billing a card, unless you remove its spending limit.

**Optional variables:** `FOUNDRY_BASE_URL` sets the agents' Foundry endpoint. Claude models in Foundry need a subscription that can buy them through Azure Marketplace, so the Foundry resource may have to come from another subscription than the sandbox; see [Microsoft Foundry](../docs/using-the-platform/microsoft-foundry.md). `AZURE_CREATE_ENTRA_APP = true` creates the platform's Entra app too; the sandbox identity then also needs the Microsoft Graph application permission `Application.ReadWrite.OwnedBy` with admin consent.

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
