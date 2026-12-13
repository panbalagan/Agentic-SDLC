# AI-DLC platform on Microsoft Azure: phase 1 foundation.
#
# This stack provisions the Azure counterparts of the AWS deployment in ../terraform. It does
# not deploy application code yet: the function apps, the Yjs app and the session pool start
# empty or with placeholder images, and phases 2-4 of the migration design move the code over.
# See README.md for what exists, what is still to come and how to deploy.

data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
  suffix      = random_string.suffix.result
  tags = merge(var.tags, {
    application = "ai-dlc"
    environment = var.environment
    managed-by  = "terraform"
  })

  # Function apps grouped by trust boundary. The broker serves the agent runtime's only data
  # path (engine-data and credential leasing), so it is its own app with its own identity.
  function_apps = {
    api = {
      max_instances = 40
      memory_mb     = 2048
      app_settings  = {}
    }
    orchestrator = {
      max_instances = 20
      memory_mb     = 2048
      app_settings = {
        DURABLE_BACKEND = var.durable_backend
      }
    }
    broker = {
      max_instances = 20
      memory_mb     = 2048
      app_settings  = {}
    }
    realtime = {
      max_instances = 20
      memory_mb     = 2048
      app_settings = {
        WEB_PUBSUB_ENDPOINT = "https://${module.realtime.hostname}"
        WEB_PUBSUB_HUB      = "events"
      }
    }
  }

  workloads = concat(keys(local.function_apps), ["yjs", "agents"])

  # The public host users reach: Front Door, absent in sandbox mode.
  app_host = module.edge.endpoint_host_name
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name_prefix}"
  location = var.location
  tags     = local.tags
}

module "network" {
  source = "./modules/network"

  name_prefix         = local.name_prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = var.vnet_address_space
  function_app_names  = keys(local.function_apps)
  tags                = local.tags
}

module "observability" {
  source = "./modules/observability"

  name_prefix         = local.name_prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

module "identity" {
  source = "./modules/identity"

  name_prefix         = local.name_prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  workloads           = local.workloads
  create_entra_app    = var.create_entra_app
  spa_redirect_uris   = concat(var.spa_redirect_uris, local.app_host == null ? [] : ["https://${local.app_host}/"])
  tags                = local.tags
}

module "data" {
  source = "./modules/data"

  project_name               = var.project_name
  environment                = var.environment
  suffix                     = local.suffix
  location                   = var.location
  resource_group_name        = azurerm_resource_group.this.name
  serverless                 = var.cosmos_serverless
  sandbox                    = var.sandbox
  deployer_ip_ranges         = var.deployer_ip_ranges
  cors_allowed_origins       = concat(local.app_host == null ? [] : ["https://${local.app_host}"], [for uri in var.spa_redirect_uris : trimsuffix(uri, "/")])
  private_endpoint_subnet_id = module.network.private_endpoint_subnet_id
  private_dns_zone_ids       = module.network.private_dns_zone_ids
  tags                       = local.tags
}

module "realtime" {
  source = "./modules/realtime"

  name_prefix         = local.name_prefix
  location            = var.location
  resource_group_name = azurerm_resource_group.this.name
  sandbox             = var.sandbox
  event_handler_url   = var.web_pubsub_event_handler_url
  tags                = local.tags
}

module "compute" {
  source = "./modules/compute"

  name_prefix                        = local.name_prefix
  project_name                       = var.project_name
  environment                        = var.environment
  suffix                             = local.suffix
  location                           = var.location
  resource_group_name                = azurerm_resource_group.this.name
  resource_group_id                  = azurerm_resource_group.this.id
  tenant_id                          = data.azurerm_client_config.current.tenant_id
  identities                         = module.identity.identities
  log_analytics_workspace_id         = module.observability.log_analytics_workspace_id
  app_insights_connection_string     = module.observability.app_insights_connection_string
  apps_subnet_id                     = module.network.apps_subnet_id
  function_subnet_ids                = module.network.function_subnet_ids
  function_apps                      = local.function_apps
  cosmos_state_endpoint              = module.data.cosmos_state_endpoint
  cosmos_state_database              = module.data.cosmos_state_database
  graph_gremlin_endpoint             = module.data.cosmos_graph_gremlin_endpoint
  graph_key_secret_id                = module.data.graph_key_secret_id
  data_blob_endpoint                 = module.data.data_blob_endpoint
  key_vault_uris                     = module.data.key_vault_uris
  runtime_grant_key_id               = module.data.runtime_grant_key_id
  entra_api_audience                 = module.identity.entra_api_audience
  foundry_base_url                   = var.foundry_base_url
  foundry_model_deployments          = var.foundry_model_deployments
  agent_runtime_image                = var.agent_runtime_image
  yjs_image                          = var.yjs_image
  agent_sessions                     = var.agent_sessions
  session_pool_api_version           = var.session_pool_api_version
  durable_backend                    = var.durable_backend
  durable_task_scheduler_api_version = var.durable_task_scheduler_api_version
  sandbox                            = var.sandbox
  tags                               = local.tags
}

module "edge" {
  source = "./modules/edge"

  # Off in sandbox mode. Switched inside the module, not with count, so that other modules can
  # read the endpoint host name without depending on the whole module (which depends on them).
  enabled = !var.sandbox

  name_prefix         = local.name_prefix
  resource_group_name = azurerm_resource_group.this.name
  origins = {
    web      = module.data.web_host
    api      = module.compute.function_apps["api"].default_hostname
    realtime = module.realtime.hostname
    yjs      = module.compute.yjs_fqdn
  }
  tags = local.tags
}
