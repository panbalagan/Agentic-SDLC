output "container_registry_id" {
  value = azurerm_container_registry.this.id
}

output "container_registry_login_server" {
  value = azurerm_container_registry.this.login_server
}

output "container_app_environment_id" {
  value = azurerm_container_app_environment.this.id
}

output "yjs_fqdn" {
  value = azurerm_container_app.yjs.ingress[0].fqdn
}

output "agent_session_pool_id" {
  value = azapi_resource.agent_sessions.id
}

output "agent_session_pool_endpoint" {
  value = azapi_resource.agent_sessions.output.properties.poolManagementEndpoint
}

output "function_apps" {
  description = "Function apps by name: id, name and default host name."
  value = merge(
    {
      broker = {
        id               = module.broker_function.id
        name             = module.broker_function.name
        default_hostname = module.broker_function.default_hostname
      }
    },
    {
      for name, app in module.function_apps : name => {
        id               = app.id
        name             = app.name
        default_hostname = app.default_hostname
      }
    },
  )
}
