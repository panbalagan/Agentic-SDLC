# Least-privilege data-plane access, one identity per workload (the IAM roles of the AWS
# deployment). The agents identity is deliberately absent from every data store: the runtime
# reaches data only through the broker's engine-data and credential endpoints.

locals {
  identities = module.identity.identities

  # Azure RBAC roles on resource scopes.
  role_assignments = {
    # Blob data and user delegation SAS for presigned uploads and downloads.
    "api|blob"          = { identity = "api", scope = module.data.data_storage_account_id, role = "Storage Blob Data Contributor" }
    "api|sas"           = { identity = "api", scope = module.data.data_storage_account_id, role = "Storage Blob Delegator" }
    "orchestrator|blob" = { identity = "orchestrator", scope = module.data.data_storage_account_id, role = "Storage Blob Data Contributor" }
    "broker|blob"       = { identity = "broker", scope = module.data.data_storage_account_id, role = "Storage Blob Data Contributor" }
    "realtime|blob"     = { identity = "realtime", scope = module.data.data_storage_account_id, role = "Storage Blob Data Reader" }
    "yjs|blob"          = { identity = "yjs", scope = module.data.data_storage_account_id, role = "Storage Blob Data Contributor" }
    # Platform secrets (provider OAuth apps, GitHub App key, graph key): read only.
    "api|kv-platform"          = { identity = "api", scope = module.data.key_vault_ids["platform"], role = "Key Vault Secrets User" }
    "orchestrator|kv-platform" = { identity = "orchestrator", scope = module.data.key_vault_ids["platform"], role = "Key Vault Secrets User" }
    "broker|kv-platform"       = { identity = "broker", scope = module.data.key_vault_ids["platform"], role = "Key Vault Secrets User" }
    "yjs|kv-platform"          = { identity = "yjs", scope = module.data.key_vault_ids["platform"], role = "Key Vault Secrets User" }
    # User and space tokens: the API writes them, the broker leases them.
    "api|kv-tokens"    = { identity = "api", scope = module.data.key_vault_ids["tokens"], role = "Key Vault Secrets Officer" }
    "broker|kv-tokens" = { identity = "broker", scope = module.data.key_vault_ids["tokens"], role = "Key Vault Secrets User" }
    # Runtime grants: the control plane signs, the broker verifies.
    "orchestrator|grant-key" = { identity = "orchestrator", scope = module.data.runtime_grant_key_resource_id, role = "Key Vault Crypto User" }
    "api|grant-key"          = { identity = "api", scope = module.data.runtime_grant_key_resource_id, role = "Key Vault Crypto User" }
    "broker|grant-key"       = { identity = "broker", scope = module.data.runtime_grant_key_resource_id, role = "Key Vault Crypto User" }
    # Server-to-client pushes.
    "api|pubsub"          = { identity = "api", scope = module.realtime.id, role = "Web PubSub Service Owner" }
    "orchestrator|pubsub" = { identity = "orchestrator", scope = module.realtime.id, role = "Web PubSub Service Owner" }
    "broker|pubsub"       = { identity = "broker", scope = module.realtime.id, role = "Web PubSub Service Owner" }
    "realtime|pubsub"     = { identity = "realtime", scope = module.realtime.id, role = "Web PubSub Service Owner" }
    # Image pulls.
    "yjs|acr"    = { identity = "yjs", scope = module.compute.container_registry_id, role = "AcrPull" }
    "agents|acr" = { identity = "agents", scope = module.compute.container_registry_id, role = "AcrPull" }
    # Starting and stopping agent sessions.
    "orchestrator|sessions" = { identity = "orchestrator", scope = module.compute.agent_session_pool_id, role = "Azure ContainerApps Session Executor" }
    "api|sessions"          = { identity = "api", scope = module.compute.agent_session_pool_id, role = "Azure ContainerApps Session Executor" }
  }

  # Cosmos DB for NoSQL data-plane RBAC (Cosmos DB Built-in Data Contributor).
  cosmos_writers = ["api", "orchestrator", "broker", "realtime", "yjs"]
}

resource "azurerm_role_assignment" "workloads" {
  for_each             = local.role_assignments
  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = local.identities[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_cosmosdb_sql_role_assignment" "workloads" {
  for_each            = toset(local.cosmos_writers)
  resource_group_name = azurerm_resource_group.this.name
  account_name        = module.data.cosmos_state_account_name
  role_definition_id  = "${module.data.cosmos_state_account_id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = local.identities[each.key].principal_id
  scope               = module.data.cosmos_state_account_id
}
