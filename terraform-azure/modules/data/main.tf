# Data stores.
#
#   DynamoDB (19 tables)        → Cosmos DB for NoSQL, one container per table
#   Neptune (Gremlin)           → Cosmos DB for Apache Gremlin
#   S3 (artifacts, snapshots…)  → Blob Storage, one private account for data
#   S3 (SPA bundle)             → a second account serving the static website to Front Door
#   SSM / Secrets Manager / KMS → two Key Vaults (platform secrets and keys; user and space
#                                 tokens), RBAC-authorized, purge protection on
#
# Every data plane except the website is reachable only through private endpoints in the
# platform VNet, plus the deployer's IP ranges for the resources Terraform writes into.

data "azurerm_client_config" "current" {}

locals {
  # The DynamoDB tables of the AWS deployment, with the hash key as partition key. GSIs have no
  # counterpart: Cosmos indexes every path, and a query on another attribute is cross-partition
  # until the data layer redesigns it (migration design, redesign 4). TTL tables get per-item
  # TTL (`ttl` in seconds), which the data layer sets from the DynamoDB expiry attribute.
  containers = {
    "sessions"                  = { partition_key = "/sessionId", ttl = true }
    "notifications"             = { partition_key = "/userId", ttl = false }
    "agent-questions"           = { partition_key = "/questionId", ttl = false }
    "yjs-documents"             = { partition_key = "/documentId", ttl = false }
    "connections"               = { partition_key = "/connectionId", ttl = true }
    "agent-outputs"             = { partition_key = "/executionId", ttl = true }
    "discussion-locks"          = { partition_key = "/lockId", ttl = true }
    "blocks"                    = { partition_key = "/pk", ttl = false }
    "environment-registry"      = { partition_key = "/pk", ttl = false }
    "discussion-read-state"     = { partition_key = "/userId", ttl = false }
    "access"                    = { partition_key = "/pk", ttl = false }
    "audit"                     = { partition_key = "/pk", ttl = false }
    "git-connections"           = { partition_key = "/userId", ttl = true }
    "git-provider-connections"  = { partition_key = "/userId", ttl = true }
    "source-control-bindings"   = { partition_key = "/projectId", ttl = false }
    "tracker-connections"       = { partition_key = "/userId", ttl = true }
    "yjs-members"               = { partition_key = "/id", ttl = true }
    "v2-executions"             = { partition_key = "/pk", ttl = true }
    "gateway-grant-retirements" = { partition_key = "/pk", ttl = true }
  }

  blob_containers = ["artifacts", "snapshots", "build-context"]

  # Globally unique names: storage accounts, Key Vaults and Cosmos accounts.
  compact = "${var.project_name}${var.environment}${var.suffix}"
}

# ── Operational state: Cosmos DB for NoSQL ──

resource "azurerm_cosmosdb_account" "state" {
  name                = "${var.project_name}-${var.environment}-state-${var.suffix}"
  location            = var.location
  resource_group_name = var.resource_group_name
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"

  # Entra ID (RBAC) only; no account keys.
  local_authentication_disabled = true
  public_network_access_enabled = false

  consistency_policy {
    # Execution fencing relies on ETag conditions inside one partition, which Session
    # consistency serves read-your-writes for within a client session.
    consistency_level = "Session"
  }

  geo_location {
    location          = var.location
    failover_priority = 0
  }

  dynamic "capabilities" {
    for_each = var.serverless ? ["EnableServerless"] : []
    content {
      name = capabilities.value
    }
  }

  tags = var.tags
}

resource "azurerm_cosmosdb_sql_database" "state" {
  name                = "aidlc"
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.state.name
}

resource "azurerm_cosmosdb_sql_container" "tables" {
  for_each              = local.containers
  name                  = each.key
  resource_group_name   = var.resource_group_name
  account_name          = azurerm_cosmosdb_account.state.name
  database_name         = azurerm_cosmosdb_sql_database.state.name
  partition_key_paths   = [each.value.partition_key]
  partition_key_version = 2
  # -1: TTL on, items expire only when they carry their own `ttl`.
  default_ttl = each.value.ttl ? -1 : null
}

# ── Knowledge graph: Cosmos DB for Apache Gremlin ──
# The Gremlin endpoint authenticates with account keys only (no Entra ID data-plane RBAC), so
# local authentication stays on and the key goes to the platform Key Vault.

resource "azurerm_cosmosdb_account" "graph" {
  name                = "${var.project_name}-${var.environment}-graph-${var.suffix}"
  location            = var.location
  resource_group_name = var.resource_group_name
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"

  public_network_access_enabled = false

  capabilities {
    name = "EnableGremlin"
  }

  dynamic "capabilities" {
    for_each = var.serverless ? ["EnableServerless"] : []
    content {
      name = capabilities.value
    }
  }

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = var.location
    failover_priority = 0
  }

  tags = var.tags
}

resource "azurerm_cosmosdb_gremlin_database" "graph" {
  name                = "aidlc"
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.graph.name
}

resource "azurerm_cosmosdb_gremlin_graph" "knowledge" {
  name                = "knowledge"
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.graph.name
  database_name       = azurerm_cosmosdb_gremlin_database.graph.name
  # Every vertex carries the space it belongs to; traversals stay inside one space.
  partition_key_path    = "/spaceId"
  partition_key_version = 2
}

# ── Blob Storage ──

resource "azurerm_storage_account" "data" {
  name                            = substr("${local.compact}data", 0, 24)
  location                        = var.location
  resource_group_name             = var.resource_group_name
  account_tier                    = "Standard"
  account_replication_type        = "ZRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  public_network_access_enabled   = true

  network_rules {
    # Sandbox: CI runners have changing IPs. Shared keys stay disabled either way.
    default_action = var.sandbox ? "Allow" : "Deny"
    bypass         = ["AzureServices"]
    ip_rules       = var.deployer_ip_ranges
  }

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 14
    }

    container_delete_retention_policy {
      days = 14
    }

    # The SPA uploads attachments straight to Blob with a SAS URL from the API.
    cors_rule {
      allowed_headers    = ["*"]
      allowed_methods    = ["GET", "PUT", "HEAD"]
      allowed_origins    = var.cors_allowed_origins
      exposed_headers    = ["ETag"]
      max_age_in_seconds = 3600
    }
  }

  tags = var.tags
}

resource "azurerm_storage_container" "data" {
  for_each              = toset(local.blob_containers)
  name                  = each.key
  storage_account_id    = azurerm_storage_account.data.id
  container_access_type = "private"
}

resource "azurerm_storage_account" "web" {
  name                            = substr("${local.compact}web", 0, 24)
  location                        = var.location
  resource_group_name             = var.resource_group_name
  account_tier                    = "Standard"
  account_replication_type        = "ZRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  tags                            = var.tags
}

resource "azurerm_storage_account_static_website" "web" {
  storage_account_id = azurerm_storage_account.web.id
  index_document     = "index.html"
  # Client-side routes: every unknown path serves the SPA.
  error_404_document = "index.html"
}

# ── Key Vault ──

resource "azurerm_key_vault" "this" {
  for_each = {
    platform = "Provider OAuth apps, the GitHub App key, the runtime grant key and the graph key."
    tokens   = "Per-user and per-space provider tokens, agent API keys and MCP secrets."
  }
  name                          = substr("${var.project_name}${var.environment}${each.key}${var.suffix}", 0, 24)
  location                      = var.location
  resource_group_name           = var.resource_group_name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = !var.sandbox
  soft_delete_retention_days    = var.sandbox ? 7 : 30
  public_network_access_enabled = true

  network_acls {
    default_action = var.sandbox ? "Allow" : "Deny"
    bypass         = "AzureServices"
    ip_rules       = var.deployer_ip_ranges
  }

  tags = merge(var.tags, { purpose = each.value })
}

# Terraform writes the grant key and the graph key, so the deployer needs data-plane roles.
resource "azurerm_role_assignment" "deployer_crypto" {
  scope                = azurerm_key_vault.this["platform"].id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "deployer_secrets" {
  scope                = azurerm_key_vault.this["platform"].id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Azure RBAC takes up to a few minutes to apply; writing the key straight after the grant
# fails with 403 on a fresh vault.
resource "time_sleep" "deployer_rbac" {
  create_duration = "90s"
  depends_on      = [azurerm_role_assignment.deployer_crypto, azurerm_role_assignment.deployer_secrets]
}

# The ES256 key that signs runtime grants (the KMS key of the AWS deployment). Only the
# orchestrator, discussions and intents identities may sign with it (root rbac.tf).
resource "azurerm_key_vault_key" "runtime_grants" {
  name         = "runtime-grants-es256"
  key_vault_id = azurerm_key_vault.this["platform"].id
  key_type     = "EC"
  curve        = "P-256"
  key_opts     = ["sign", "verify"]

  depends_on = [time_sleep.deployer_rbac]
}

resource "azurerm_key_vault_secret" "graph_key" {
  name         = "graph-primary-key"
  value        = azurerm_cosmosdb_account.graph.primary_key
  key_vault_id = azurerm_key_vault.this["platform"].id
  content_type = "Cosmos DB for Apache Gremlin account key"

  depends_on = [time_sleep.deployer_rbac]
}

# ── Private endpoints ──

locals {
  private_endpoints = {
    state = {
      resource_id = azurerm_cosmosdb_account.state.id
      subresource = "Sql"
      dns_zone    = "cosmos_sql"
    }
    graph = {
      resource_id = azurerm_cosmosdb_account.graph.id
      subresource = "Gremlin"
      dns_zone    = "cosmos_gremlin"
    }
    blob = {
      resource_id = azurerm_storage_account.data.id
      subresource = "blob"
      dns_zone    = "blob"
    }
    kv-platform = {
      resource_id = azurerm_key_vault.this["platform"].id
      subresource = "vault"
      dns_zone    = "key_vault"
    }
    kv-tokens = {
      resource_id = azurerm_key_vault.this["tokens"].id
      subresource = "vault"
      dns_zone    = "key_vault"
    }
  }
}

resource "azurerm_private_endpoint" "this" {
  for_each            = local.private_endpoints
  name                = "${var.project_name}-${var.environment}-pe-${each.key}"
  location            = var.location
  resource_group_name = var.resource_group_name
  subnet_id           = var.private_endpoint_subnet_id

  private_service_connection {
    name                           = "${each.key}-connection"
    private_connection_resource_id = each.value.resource_id
    subresource_names              = [each.value.subresource]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [var.private_dns_zone_ids[each.value.dns_zone]]
  }

  tags = var.tags
}
