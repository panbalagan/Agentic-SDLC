output "app_url" {
  description = "The platform's single public URL (Front Door). Null in sandbox mode, which has no Front Door."
  value       = local.app_host == null ? null : "https://${local.app_host}"
}

output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "entra_client_id" {
  description = "Client ID the SPA's MSAL configuration and the API's token check use."
  value       = module.identity.entra_client_id
}

output "entra_api_audience" {
  value = module.identity.entra_api_audience
}

output "container_registry" {
  value = module.compute.container_registry_login_server
}

output "function_apps" {
  value = module.compute.function_apps
}

output "agent_session_pool_endpoint" {
  value = module.compute.agent_session_pool_endpoint
}

output "cosmos_state_endpoint" {
  value = module.data.cosmos_state_endpoint
}

output "key_vault_uris" {
  value = module.data.key_vault_uris
}

output "nat_egress_public_ip" {
  description = "Allow-list this address at Git hosts and other services that filter by source IP."
  value       = module.network.nat_public_ip
}

output "front_door_id" {
  description = "Value of the X-Azure-FDID header that origins should require. Null in sandbox mode."
  value       = one(module.edge[*].profile_resource_guid)
}

output "yjs_url" {
  description = "Yjs server URL. In sandbox mode, test against this and the function app host names directly."
  value       = "https://${module.compute.yjs_fqdn}"
}
