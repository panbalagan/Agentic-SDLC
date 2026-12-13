# Application WebSocket API → Azure Web PubSub.
#
# Clients get a connection URL from the realtime function's negotiate endpoint after their
# Entra token is checked, as the API Gateway WebSocket authorizer did. Server-to-client pushes
# (agent progress, notifications) go through the Web PubSub REST API with the function's
# managed identity instead of execute-api:ManageConnections. The event handler is added once
# the realtime function exists (web_pubsub_event_handler_url).

variable "name_prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "sandbox" {
  description = "Free tier (one unit, 20 connections, no SLA) for disposable test deployments."
  type        = bool
}

variable "event_handler_url" {
  type      = string
  sensitive = true
}

variable "tags" {
  type = map(string)
}

resource "azurerm_web_pubsub" "this" {
  name                = "${var.name_prefix}-wps"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = var.sandbox ? "Free_F1" : "Standard_S1"
  capacity            = 1

  # Entra ID only: no access keys.
  local_auth_enabled = false
  aad_auth_enabled   = true

  tags = var.tags
}

resource "azurerm_web_pubsub_hub" "events" {
  name          = "events"
  web_pubsub_id = azurerm_web_pubsub.this.id

  anonymous_connections_enabled = false

  dynamic "event_handler" {
    for_each = nonsensitive(var.event_handler_url != "") ? [1] : []
    content {
      url_template       = var.event_handler_url
      user_event_pattern = "*"
      system_events      = ["connect", "connected", "disconnected"]
    }
  }
}

output "id" {
  value = azurerm_web_pubsub.this.id
}

output "hostname" {
  value = azurerm_web_pubsub.this.hostname
}
