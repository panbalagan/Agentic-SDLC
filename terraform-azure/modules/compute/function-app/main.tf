# One Flex Consumption function app (Linux, Node 22) with its own plan, deployment container,
# user-assigned identity and delegated subnet. Flex Consumption runs one app per plan.

variable "name" {
  type = string
}

variable "plan_name" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "storage_account_name" {
  type = string
}

variable "storage_blob_endpoint" {
  type = string
}

variable "deployment_container" {
  type = string
}

variable "identity" {
  description = "The app's user-assigned identity: id, principal_id and client_id."
  type = object({
    id           = string
    principal_id = string
    client_id    = string
  })
}

variable "subnet_id" {
  type = string
}

variable "max_instances" {
  type = number
}

variable "memory_mb" {
  type = number
}

variable "app_settings" {
  type      = map(string)
  sensitive = true
}

variable "storage_role_assignments" {
  description = "IDs of the role assignments on the host storage account; the app waits for them."
  type        = list(string)
}

variable "tags" {
  type = map(string)
}

resource "azurerm_service_plan" "this" {
  name                = var.plan_name
  location            = var.location
  resource_group_name = var.resource_group_name
  os_type             = "Linux"
  sku_name            = "FC1"
  tags                = var.tags
}

resource "terraform_data" "storage_roles_ready" {
  input = var.storage_role_assignments
}

resource "azurerm_function_app_flex_consumption" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = var.resource_group_name
  service_plan_id     = azurerm_service_plan.this.id

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${var.storage_blob_endpoint}${var.deployment_container}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = var.identity.id

  runtime_name           = "node"
  runtime_version        = "22"
  maximum_instance_count = var.max_instances
  instance_memory_in_mb  = var.memory_mb

  virtual_network_subnet_id = var.subnet_id

  identity {
    type         = "UserAssigned"
    identity_ids = [var.identity.id]
  }

  site_config {}

  app_settings = var.app_settings

  depends_on = [terraform_data.storage_roles_ready]

  tags = var.tags
}

output "id" {
  value = azurerm_function_app_flex_consumption.this.id
}

output "name" {
  value = azurerm_function_app_flex_consumption.this.name
}

output "default_hostname" {
  value = azurerm_function_app_flex_consumption.this.default_hostname
}
