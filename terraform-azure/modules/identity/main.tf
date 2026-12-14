# Workload identities and the Entra ID app registration.
#
# One user-assigned managed identity per workload, each granted only what it uses (see
# rbac.tf in the root). The session pool's identity reaches nothing but the container
# registry: agent runs get data only through the engine-data and credential-broker functions.
#
# The app registration replaces Cognito. The platform's Cognito groups become app roles, so
# Entra tokens carry a `roles` claim; assign the roles to Entra groups in the enterprise
# application. The SPA signs in with MSAL (authorization code + PKCE) and requests the
# `access_as_user` scope of the same app.

variable "name_prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "workloads" {
  description = "Workload names that get a managed identity."
  type        = list(string)
}

variable "create_entra_app" {
  type = bool
}

variable "spa_redirect_uris" {
  type = list(string)
}

variable "tags" {
  type = map(string)
}

locals {
  # The Cognito groups of the AWS deployment, as app roles.
  app_roles = {
    platform-admin = "Administers the platform: Admin page, workflow and block authoring, user management."
    member         = "Legacy role kept for existing installs; space access comes from space membership."
    approver       = "Legacy role kept for existing installs; space access comes from space membership."
    owner          = "Legacy role kept for existing installs; space access comes from space membership."
  }
}

resource "azurerm_user_assigned_identity" "this" {
  for_each            = toset(var.workloads)
  name                = "${var.name_prefix}-id-${each.key}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "random_uuid" "app_role" {
  for_each = var.create_entra_app ? local.app_roles : {}
}

resource "random_uuid" "api_scope" {
  count = var.create_entra_app ? 1 : 0
}

resource "azuread_application" "platform" {
  count            = var.create_entra_app ? 1 : 0
  display_name     = "${var.name_prefix}-ai-dlc"
  sign_in_audience = "AzureADMyOrg"
  identifier_uris  = ["api://${var.name_prefix}-ai-dlc"]

  api {
    requested_access_token_version = 2

    oauth2_permission_scope {
      id                         = random_uuid.api_scope[0].result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Use the AI-DLC platform"
      admin_consent_description  = "Lets the AI-DLC web app call the platform API as the signed-in user."
      user_consent_display_name  = "Use the AI-DLC platform"
      user_consent_description   = "Lets the AI-DLC web app call the platform API as you."
    }
  }

  dynamic "app_role" {
    for_each = local.app_roles
    content {
      id                   = random_uuid.app_role[app_role.key].result
      value                = app_role.key
      display_name         = app_role.key
      description          = app_role.value
      allowed_member_types = ["User"]
      enabled              = true
    }
  }

  single_page_application {
    redirect_uris = var.spa_redirect_uris
  }
}

resource "azuread_service_principal" "platform" {
  count                        = var.create_entra_app ? 1 : 0
  client_id                    = azuread_application.platform[0].client_id
  app_role_assignment_required = false
}

output "identities" {
  description = "Managed identities by workload: id, principal_id and client_id."
  value = {
    for name, identity in azurerm_user_assigned_identity.this : name => {
      id           = identity.id
      principal_id = identity.principal_id
      client_id    = identity.client_id
    }
  }
}

output "entra_client_id" {
  value = var.create_entra_app ? azuread_application.platform[0].client_id : null
}

output "entra_api_audience" {
  value = var.create_entra_app ? "api://${var.name_prefix}-ai-dlc" : null
}
