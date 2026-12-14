variable "subscription_id" {
  description = "Azure subscription to deploy into."
  type        = string
}

variable "project_name" {
  description = "Short name used as the prefix of every resource name. Lowercase letters and digits, 2-10 characters."
  type        = string
  default     = "aidlc"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.project_name))
    error_message = "project_name must be 2-10 lowercase letters or digits, starting with a letter."
  }
}

variable "environment" {
  description = "Environment name, such as dev or prod. Lowercase letters and digits, up to 8 characters."
  type        = string
  default     = "dev"

  validation {
    condition     = can(regex("^[a-z0-9]{1,8}$", var.environment))
    error_message = "environment must be 1-8 lowercase letters or digits."
  }
}

variable "location" {
  description = "Azure region. It must offer Container Apps dynamic sessions with custom containers; check the region list before choosing."
  type        = string
  default     = "eastus"
}

variable "sandbox" {
  description = "Cheap, disposable test deployment: no Front Door (call the function apps and container apps on their own URLs), Web PubSub Free, Container Registry Basic, Yjs scaled to zero, Key Vault without purge protection, and Key Vault and data storage open to public networks (still Entra ID only, no keys) so CI runners can write to them. Never use for real data."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags added to every resource."
  type        = map(string)
  default     = {}
}

variable "vnet_address_space" {
  description = "Address space of the platform VNet. A /16 leaves room for the Container Apps, function and private endpoint subnets."
  type        = string
  default     = "10.40.0.0/16"

  validation {
    condition     = can(cidrhost(var.vnet_address_space, 0)) && tonumber(split("/", var.vnet_address_space)[1]) <= 16
    error_message = "vnet_address_space must be a CIDR block of /16 or larger."
  }
}

variable "deployer_ip_ranges" {
  description = "Public IP ranges (CIDR) of the machines or runners that run Terraform. Key Vault and the data storage account deny all other public traffic; Terraform needs data-plane access to create the grant key and secrets."
  type        = list(string)
  default     = []
}

variable "cosmos_serverless" {
  description = "Run both Cosmos DB accounts in serverless mode. Right for development and light use; switch to provisioned autoscale for production load."
  type        = bool
  default     = true
}

variable "create_entra_app" {
  description = "Create the Microsoft Entra ID app registration that replaces Cognito: one app with the platform's app roles, an API scope and the SPA redirect URIs. Needs permission to create applications in the tenant."
  type        = bool
  default     = true
}

variable "spa_redirect_uris" {
  description = "Extra SPA redirect URIs for the Entra app, such as http://localhost:5173/ for local frontend development. The Front Door URL is always added."
  type        = list(string)
  default     = []
}

variable "foundry_base_url" {
  description = "Claude in Microsoft Foundry endpoint for the agents, https://<resource>.services.ai.azure.com/anthropic. The Foundry API key itself is saved through the platform's agent credential settings, never in Terraform."
  type        = string
  default     = ""

  validation {
    condition     = var.foundry_base_url == "" || can(regex("^https://[^\\s/?#@:]+(:[0-9]{1,5})?/anthropic/?$", var.foundry_base_url))
    error_message = "foundry_base_url must be empty or an HTTPS URL ending in /anthropic."
  }
}

variable "foundry_model_deployments" {
  description = "Foundry deployment names for the aliases opus, sonnet and haiku. Unset aliases default to deployments named after their model IDs."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for alias in keys(var.foundry_model_deployments) : contains(["opus", "sonnet", "haiku"], alias)])
    error_message = "foundry_model_deployments keys must be opus, sonnet or haiku."
  }
}

variable "agent_runtime_image" {
  description = "Container image of the agent runtime (lambda/agentcore, built for linux/amd64) for the session pool. The default is a placeholder until the image is pushed to the registry."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "yjs_image" {
  description = "Container image of the Yjs collaboration server (lambda/yjs-server). The default is a placeholder until the image is pushed to the registry."
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "agent_sessions" {
  description = "Session pool sizing for agent runs. cooldown_seconds is how long an idle session (a parked gate, a finished stage) keeps its workspace before Azure deletes it."
  type = object({
    max_concurrent    = number
    ready_instances   = number
    cooldown_seconds  = number
    cpu               = number
    memory            = string
    workload_max_size = number
  })
  default = {
    max_concurrent    = 20
    ready_instances   = 0
    cooldown_seconds  = 3600
    cpu               = 2
    memory            = "4Gi"
    workload_max_size = 4
  }
}

variable "session_pool_api_version" {
  description = "ARM API version for Microsoft.App/sessionPools. Dynamic sessions are in preview; confirm the current version with `az provider show -n Microsoft.App --query \"resourceTypes[?resourceType=='sessionPools'].apiVersions\"`."
  type        = string
  default     = "2025-02-02-preview"
}

variable "durable_backend" {
  description = "Durable Functions storage backend for the orchestrator: azure_storage (works everywhere, no extra resource) or durable_task_scheduler (the recommended managed backend)."
  type        = string
  default     = "azure_storage"

  validation {
    condition     = contains(["azure_storage", "durable_task_scheduler"], var.durable_backend)
    error_message = "durable_backend must be azure_storage or durable_task_scheduler."
  }
}

variable "durable_task_scheduler_api_version" {
  description = "ARM API version for Microsoft.DurableTask/schedulers, used only with durable_backend = durable_task_scheduler."
  type        = string
  default     = "2025-11-01"
}

variable "web_pubsub_event_handler_url" {
  description = "URL template of the Web PubSub event handler (the realtime function's webpubsub webhook, with its extension key). Empty until the realtime function app is deployed in phase 2."
  type        = string
  default     = ""
  sensitive   = true
}
