variable "name_prefix" {
  type = string
}

variable "project_name" {
  type = string
}

variable "environment" {
  type = string
}

variable "suffix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "resource_group_id" {
  type = string
}

variable "tenant_id" {
  type = string
}

variable "identities" {
  description = "Managed identities by workload (yjs, agents, api, orchestrator, broker, realtime)."
  type = map(object({
    id           = string
    principal_id = string
    client_id    = string
  }))
}

variable "log_analytics_workspace_id" {
  type = string
}

variable "app_insights_connection_string" {
  type      = string
  sensitive = true
}

variable "apps_subnet_id" {
  type = string
}

variable "function_subnet_ids" {
  type = map(string)
}

variable "function_apps" {
  description = "Function apps by name. Must include broker."
  type = map(object({
    max_instances = number
    memory_mb     = number
    app_settings  = map(string)
  }))

  validation {
    condition     = contains(keys(var.function_apps), "broker")
    error_message = "function_apps must include the broker app."
  }
}

variable "cosmos_state_endpoint" {
  type = string
}

variable "cosmos_state_database" {
  type = string
}

variable "graph_gremlin_endpoint" {
  type = string
}

variable "graph_key_secret_id" {
  type = string
}

variable "data_blob_endpoint" {
  type = string
}

variable "key_vault_uris" {
  type = map(string)
}

variable "runtime_grant_key_id" {
  type = string
}

variable "entra_api_audience" {
  type = string
}

variable "foundry_base_url" {
  type = string
}

variable "foundry_model_deployments" {
  type = map(string)
}

variable "agent_runtime_image" {
  type = string
}

variable "yjs_image" {
  type = string
}

variable "agent_sessions" {
  type = object({
    max_concurrent    = number
    ready_instances   = number
    cooldown_seconds  = number
    cpu               = number
    memory            = string
    workload_max_size = number
  })
}

variable "session_pool_api_version" {
  type = string
}

variable "durable_backend" {
  type = string
}

variable "durable_task_scheduler_api_version" {
  type = string
}

variable "sandbox" {
  description = "Container Registry Basic and the Yjs app scaled to zero, for disposable test deployments."
  type        = bool
}

variable "tags" {
  type = map(string)
}
