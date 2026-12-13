terraform {
  # Cross-variable validation and provider-defined functions.
  required_version = ">= 1.9"

  # Remote state in an Azure storage account (see bootstrap/sandbox-setup.sh). Pass its
  # names with -backend-config at init; `terraform init -backend=false` skips it for validate.
  backend "azurerm" {}

  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
      # rbac_authorization_enabled on Key Vault, Flex Consumption function apps.
      version = "~> 4.45"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.4"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.4"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id

  # Storage accounts run with shared keys disabled, so data-plane calls use Entra ID.
  storage_use_azuread = true

  features {
    key_vault {
      # Purge protection is on: deleted vaults and keys stay recoverable for the retention period.
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

provider "azapi" {}

provider "azuread" {}
