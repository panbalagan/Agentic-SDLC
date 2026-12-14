# Private networking: one VNet with a delegated subnet for the Container Apps environment
# (Yjs server and the agent session pool), one delegated subnet per Flex Consumption function
# app, and a subnet for private endpoints. Outbound traffic leaves through one NAT gateway, so
# Git hosts and Microsoft Foundry see a single static address, as with the AWS NAT gateways.

locals {
  # /23 for the Container Apps environment (workload profiles need at least /27; /23 leaves
  # room for the session pool's dedicated profile to scale).
  apps_prefix = cidrsubnet(var.address_space, 7, 0)
  # 10.x.2.0/24 split into /26 subnets, one per function app.
  function_prefixes = {
    for index, name in var.function_app_names : name => cidrsubnet(cidrsubnet(var.address_space, 8, 2), 2, index)
  }
  private_endpoint_prefix = cidrsubnet(var.address_space, 8, 3)

  private_dns_zones = {
    cosmos_sql     = "privatelink.documents.azure.com"
    cosmos_gremlin = "privatelink.gremlin.cosmos.azure.com"
    blob           = "privatelink.blob.core.windows.net"
    key_vault      = "privatelink.vaultcore.azure.net"
  }
}

resource "azurerm_virtual_network" "this" {
  name                = "${var.name_prefix}-vnet"
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = [var.address_space]
  tags                = var.tags
}

resource "azurerm_subnet" "apps" {
  name                 = "snet-apps"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.apps_prefix]

  delegation {
    name = "container-apps"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "functions" {
  for_each             = local.function_prefixes
  name                 = "snet-fn-${each.key}"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [each.value]

  # Flex Consumption apps integrate with a subnet delegated to Microsoft.App/environments.
  delegation {
    name = "flex-consumption"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "private_endpoints" {
  name                 = "snet-private-endpoints"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.private_endpoint_prefix]
}

resource "azurerm_public_ip" "nat" {
  name                = "${var.name_prefix}-nat-ip"
  location            = var.location
  resource_group_name = var.resource_group_name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_nat_gateway" "this" {
  name                = "${var.name_prefix}-nat"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku_name            = "Standard"
  tags                = var.tags
}

resource "azurerm_nat_gateway_public_ip_association" "this" {
  nat_gateway_id       = azurerm_nat_gateway.this.id
  public_ip_address_id = azurerm_public_ip.nat.id
}

resource "azurerm_subnet_nat_gateway_association" "apps" {
  subnet_id      = azurerm_subnet.apps.id
  nat_gateway_id = azurerm_nat_gateway.this.id
}

resource "azurerm_subnet_nat_gateway_association" "functions" {
  for_each       = azurerm_subnet.functions
  subnet_id      = each.value.id
  nat_gateway_id = azurerm_nat_gateway.this.id
}

resource "azurerm_private_dns_zone" "this" {
  for_each            = local.private_dns_zones
  name                = each.value
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each              = local.private_dns_zones
  name                  = "${var.name_prefix}-${replace(each.key, "_", "-")}"
  resource_group_name   = var.resource_group_name
  private_dns_zone_name = azurerm_private_dns_zone.this[each.key].name
  virtual_network_id    = azurerm_virtual_network.this.id
  tags                  = var.tags
}
