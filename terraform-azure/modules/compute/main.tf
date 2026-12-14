# Compute.
#
#   ECR + CodeBuild             → Container Registry (builds run as ACR Tasks in phase 3)
#   ECS Fargate (Yjs) + ALB     → a container app in a workload-profile environment
#   Bedrock AgentCore runtime   → a custom-container session pool (dynamic sessions, Hyper-V)
#   Lambda (45 functions)       → four Flex Consumption function apps, grouped by trust boundary
#   Lambda durable execution    → Durable Functions in the orchestrator app
#
# Images default to a placeholder; push the real images to the registry and set
# agent_runtime_image / yjs_image.

terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
    azapi = {
      source = "Azure/azapi"
    }
  }
}

locals {
  compact = "${var.project_name}${var.environment}${var.suffix}"

  common_app_settings = {
    CLOUD_PROVIDER                        = "azure"
    APPLICATIONINSIGHTS_CONNECTION_STRING = var.app_insights_connection_string
    COSMOS_ENDPOINT                       = var.cosmos_state_endpoint
    COSMOS_DATABASE                       = var.cosmos_state_database
    BLOB_ENDPOINT                         = var.data_blob_endpoint
    KEY_VAULT_PLATFORM_URI                = var.key_vault_uris["platform"]
    KEY_VAULT_TOKENS_URI                  = var.key_vault_uris["tokens"]
  }

  # Inference routing for the agent runtime, as on AWS (FOUNDRY_BASE_URL, AIDLC_MODEL_ALIASES).
  foundry_env = merge(
    var.foundry_base_url != "" ? { FOUNDRY_BASE_URL = var.foundry_base_url } : {},
    length(var.foundry_model_deployments) > 0 ? { AIDLC_MODEL_ALIASES = jsonencode(var.foundry_model_deployments) } : {},
  )
}

# ── Container Registry ──

resource "azurerm_container_registry" "this" {
  name                = substr("${local.compact}acr", 0, 50)
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = var.sandbox ? "Basic" : "Standard"
  admin_enabled       = false
  tags                = var.tags
}

# ── Container Apps environment ──

resource "azurerm_container_app_environment" "this" {
  name                       = "${var.name_prefix}-cae"
  location                   = var.location
  resource_group_name        = var.resource_group_name
  log_analytics_workspace_id = var.log_analytics_workspace_id
  infrastructure_subnet_id   = var.apps_subnet_id

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  # Custom container session pools need an environment with workload profiles; this dedicated
  # profile scales from zero and is there for pool sizes beyond the consumption profile. Left
  # out in sandbox mode: any dedicated profile adds the Dedicated plan management fee by the hour.
  dynamic "workload_profile" {
    for_each = var.sandbox ? [] : ["agents"]
    content {
      name                  = workload_profile.value
      workload_profile_type = "D4"
      minimum_count         = 0
      maximum_count         = var.agent_sessions.workload_max_size
    }
  }

  tags = var.tags
}

# ── Yjs collaboration server ──
# Standalone mode (one process owns every document), as the AWS default. Front Door is the only
# client; the app should check the X-Azure-FDID header against the profile's ID (phase 2).

resource "azurerm_container_app" "yjs" {
  name                         = "${var.name_prefix}-yjs"
  container_app_environment_id = azurerm_container_app_environment.this.id
  resource_group_name          = var.resource_group_name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"

  identity {
    type         = "UserAssigned"
    identity_ids = [var.identities["yjs"].id]
  }

  registry {
    server   = azurerm_container_registry.this.login_server
    identity = var.identities["yjs"].id
  }

  ingress {
    external_enabled = true
    target_port      = 1234
    transport        = "auto"

    traffic_weight {
      percentage      = 100
      latest_revision = true
    }
  }

  template {
    min_replicas = var.sandbox ? 0 : 1
    max_replicas = 1

    container {
      name   = "yjs"
      image  = var.yjs_image
      cpu    = 0.5
      memory = "1Gi"

      dynamic "env" {
        for_each = merge(local.common_app_settings, {
          AZURE_CLIENT_ID = var.identities["yjs"].client_id
          PORT            = "1234"
        })
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  tags = var.tags
}

# ── Agent runtime: custom container session pool ──
# One session per intent (the session identifier replaces AgentCore's runtimeSessionId). The
# container keeps the AgentCore contract: GET /ping and POST /invocations on port 8080.
# The pool identity is available in the session so the runtime can call the engine-data and
# credential-broker functions; the agent CLI never sees it (IDENTITY_* is stripped from its
# environment, lambda/shared/runtime-credential-env.js). Its only role is AcrPull.

resource "azapi_resource" "agent_sessions" {
  type      = "Microsoft.App/sessionPools@${var.session_pool_api_version}"
  name      = "${var.name_prefix}-agents"
  parent_id = var.resource_group_id
  location  = var.location
  tags      = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [var.identities["agents"].id]
  }

  # Preview resource: ARM validates the body at apply time.
  schema_validation_enabled = false

  body = {
    properties = {
      environmentId      = azurerm_container_app_environment.this.id
      poolManagementType = "Dynamic"
      containerType      = "CustomContainer"
      scaleConfiguration = {
        maxConcurrentSessions = var.agent_sessions.max_concurrent
        readySessionInstances = var.agent_sessions.ready_instances
      }
      dynamicPoolConfiguration = {
        lifecycleConfiguration = {
          lifecycleType           = "Timed"
          cooldownPeriodInSeconds = var.agent_sessions.cooldown_seconds
        }
      }
      sessionNetworkConfiguration = {
        status = "EgressEnabled"
      }
      managedIdentitySettings = [
        {
          identity  = var.identities["agents"].id
          lifecycle = "Main"
        }
      ]
      customContainerTemplate = {
        registryCredentials = {
          server   = azurerm_container_registry.this.login_server
          identity = var.identities["agents"].id
        }
        containers = [
          {
            name  = "agent-runtime"
            image = var.agent_runtime_image
            resources = {
              cpu    = var.agent_sessions.cpu
              memory = var.agent_sessions.memory
            }
            env = [
              for name, value in merge(local.foundry_env, {
                CLOUD_PROVIDER  = "azure"
                AZURE_CLIENT_ID = var.identities["agents"].client_id
                # The runtime reaches data only through these functions (engine-data mode).
                ENGINE_DATA_FUNCTION_URL              = "https://${module.broker_function.default_hostname}/api/engine-data"
                CREDENTIAL_BROKER_URL                 = "https://${module.broker_function.default_hostname}/api/credential-broker"
                APPLICATIONINSIGHTS_CONNECTION_STRING = var.app_insights_connection_string
              }) : { name = name, value = value }
            ]
          }
        ]
        ingress = {
          targetPort = 8080
        }
      }
    }
  }

  response_export_values = ["properties.poolManagementEndpoint"]
}

# ── Function apps (Flex Consumption) ──
# api          REST handlers (the 118 API Gateway methods), Entra JWT checked in middleware
# orchestrator Durable Functions: the v2 orchestrator and its activities
# broker       credential broker and engine-data, the only data path of the agent runtime
# realtime     Web PubSub negotiate and event handlers, notifications

resource "azurerm_storage_account" "functions" {
  name                            = substr("${local.compact}fn", 0, 24)
  location                        = var.location
  resource_group_name             = var.resource_group_name
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  tags                            = var.tags
}

resource "azurerm_storage_container" "deployments" {
  for_each              = var.function_apps
  name                  = "deploy-${each.key}"
  storage_account_id    = azurerm_storage_account.functions.id
  container_access_type = "private"
}

# The host's own storage (triggers, Durable Functions state on azure_storage) via identity.
resource "azurerm_role_assignment" "functions_storage" {
  for_each = {
    for pair in setproduct(keys(var.function_apps), [
      "Storage Blob Data Owner",
      "Storage Queue Data Contributor",
      "Storage Table Data Contributor",
    ]) : "${pair[0]}|${pair[1]}" => { app = pair[0], role = pair[1] }
  }
  scope                = azurerm_storage_account.functions.id
  role_definition_name = each.value.role
  principal_id         = var.identities[each.value.app].principal_id
}

# The broker is built first and on its own: the session pool needs its host name, and the
# other apps need the session pool's endpoint.
locals {
  function_settings = {
    for name in keys(var.function_apps) : name => merge(
      local.common_app_settings,
      {
        AZURE_CLIENT_ID                  = var.identities[name].client_id
        AzureWebJobsStorage__accountName = azurerm_storage_account.functions.name
        AzureWebJobsStorage__credential  = "managedidentity"
        AzureWebJobsStorage__clientId    = var.identities[name].client_id
        ENTRA_TENANT_ID                  = var.tenant_id
        ENTRA_API_AUDIENCE               = coalesce(var.entra_api_audience, "unset")
        KEY_VAULT_GRANT_KEY_ID           = var.runtime_grant_key_id
        GRAPH_GREMLIN_ENDPOINT           = var.graph_gremlin_endpoint
        GRAPH_KEY_SECRET_ID              = var.graph_key_secret_id
      },
      var.function_apps[name].app_settings,
    )
  }
}

module "broker_function" {
  source = "./function-app"

  name                     = "${var.name_prefix}-broker-${var.suffix}"
  plan_name                = "${var.name_prefix}-plan-broker"
  location                 = var.location
  resource_group_name      = var.resource_group_name
  storage_account_name     = azurerm_storage_account.functions.name
  storage_blob_endpoint    = azurerm_storage_account.functions.primary_blob_endpoint
  deployment_container     = azurerm_storage_container.deployments["broker"].name
  identity                 = var.identities["broker"]
  subnet_id                = var.function_subnet_ids["broker"]
  max_instances            = var.function_apps["broker"].max_instances
  memory_mb                = var.function_apps["broker"].memory_mb
  app_settings             = local.function_settings["broker"]
  storage_role_assignments = [for key, assignment in azurerm_role_assignment.functions_storage : assignment.id if startswith(key, "broker|")]
  tags                     = var.tags
}

module "function_apps" {
  source   = "./function-app"
  for_each = { for name, app in var.function_apps : name => app if name != "broker" }

  name                  = "${var.name_prefix}-${each.key}-${var.suffix}"
  plan_name             = "${var.name_prefix}-plan-${each.key}"
  location              = var.location
  resource_group_name   = var.resource_group_name
  storage_account_name  = azurerm_storage_account.functions.name
  storage_blob_endpoint = azurerm_storage_account.functions.primary_blob_endpoint
  deployment_container  = azurerm_storage_container.deployments[each.key].name
  identity              = var.identities[each.key]
  subnet_id             = var.function_subnet_ids[each.key]
  max_instances         = each.value.max_instances
  memory_mb             = each.value.memory_mb
  app_settings = merge(
    local.function_settings[each.key],
    {
      AGENT_SESSION_POOL_ENDPOINT = azapi_resource.agent_sessions.output.properties.poolManagementEndpoint
      CREDENTIAL_BROKER_URL       = "https://${module.broker_function.default_hostname}/api/credential-broker"
    },
    each.key == "orchestrator" && var.durable_backend == "durable_task_scheduler" ? {
      DURABLE_TASK_SCHEDULER_CONNECTION_STRING = "Endpoint=${azapi_resource.durable_task_scheduler[0].output.properties.endpoint};Authentication=ManagedIdentity;ClientID=${var.identities["orchestrator"].client_id}"
      DURABLE_TASK_HUB_NAME                    = "aidlc"
    } : {},
  )
  storage_role_assignments = [for key, assignment in azurerm_role_assignment.functions_storage : assignment.id if startswith(key, "${each.key}|")]
  tags                     = var.tags
}

# ── Durable Task Scheduler (optional managed backend for the orchestrator) ──

resource "azapi_resource" "durable_task_scheduler" {
  count     = var.durable_backend == "durable_task_scheduler" ? 1 : 0
  type      = "Microsoft.DurableTask/schedulers@${var.durable_task_scheduler_api_version}"
  name      = "${var.name_prefix}-dts"
  parent_id = var.resource_group_id
  location  = var.location
  tags      = var.tags

  schema_validation_enabled = false

  body = {
    properties = {
      ipAllowlist = ["0.0.0.0/0"]
      sku = {
        name = "Consumption"
      }
    }
  }

  response_export_values = ["properties.endpoint"]
}

resource "azapi_resource" "durable_task_hub" {
  count     = var.durable_backend == "durable_task_scheduler" ? 1 : 0
  type      = "Microsoft.DurableTask/schedulers/taskHubs@${var.durable_task_scheduler_api_version}"
  name      = "aidlc"
  parent_id = azapi_resource.durable_task_scheduler[0].id

  schema_validation_enabled = false

  body = {
    properties = {}
  }
}
