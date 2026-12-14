output "vnet_id" {
  value = azurerm_virtual_network.this.id
}

output "apps_subnet_id" {
  value = azurerm_subnet.apps.id
}

output "function_subnet_ids" {
  value = { for name, subnet in azurerm_subnet.functions : name => subnet.id }
}

output "private_endpoint_subnet_id" {
  value = azurerm_subnet.private_endpoints.id
}

output "private_dns_zone_ids" {
  description = "Private DNS zone IDs keyed by cosmos_sql, cosmos_gremlin, blob and key_vault."
  value       = { for key, zone in azurerm_private_dns_zone.this : key => zone.id }
}

output "nat_public_ip" {
  description = "The single outbound address of the platform, to allow-list at Git hosts and Foundry."
  value       = azurerm_public_ip.nat.ip_address
}
