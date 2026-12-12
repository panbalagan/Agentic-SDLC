output "cosmos_state_account_id" {
  value = azurerm_cosmosdb_account.state.id
}

output "cosmos_state_account_name" {
  value = azurerm_cosmosdb_account.state.name
}

output "cosmos_state_endpoint" {
  value = azurerm_cosmosdb_account.state.endpoint
}

output "cosmos_state_database" {
  value = azurerm_cosmosdb_sql_database.state.name
}

output "cosmos_graph_account_id" {
  value = azurerm_cosmosdb_account.graph.id
}

output "cosmos_graph_gremlin_endpoint" {
  description = "wss endpoint for the Gremlin driver: wss://<account>.gremlin.cosmos.azure.com:443/."
  value       = "wss://${azurerm_cosmosdb_account.graph.name}.gremlin.cosmos.azure.com:443/"
}

output "graph_key_secret_id" {
  value = azurerm_key_vault_secret.graph_key.versionless_id
}

output "data_storage_account_id" {
  value = azurerm_storage_account.data.id
}

output "data_blob_endpoint" {
  value = azurerm_storage_account.data.primary_blob_endpoint
}

output "web_storage_account_id" {
  value = azurerm_storage_account.web.id
}

output "web_host" {
  description = "Host of the static website that serves the SPA bundle."
  value       = azurerm_storage_account.web.primary_web_host
}

output "key_vault_ids" {
  value = { for name, vault in azurerm_key_vault.this : name => vault.id }
}

output "key_vault_uris" {
  value = { for name, vault in azurerm_key_vault.this : name => vault.vault_uri }
}

output "runtime_grant_key_id" {
  description = "Versionless key ID the grant signer uses."
  value       = azurerm_key_vault_key.runtime_grants.versionless_id
}

output "runtime_grant_key_resource_id" {
  description = "ARM ID of the grant key, the scope of its role assignments."
  value       = azurerm_key_vault_key.runtime_grants.resource_versionless_id
}
