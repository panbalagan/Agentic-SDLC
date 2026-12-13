# CloudFront + WAF → Azure Front Door Premium + WAF policy.
#
# One endpoint multiplexes all client traffic, as the CloudFront distribution did:
#   /*         → the SPA (static website)
#   /api/*     → the api function app (Functions' default /api route prefix)
#   /client/*  → Web PubSub (application WebSocket)
#   /yjs/*     → the Yjs collaboration server
# The SPA's API, WebSocket and Yjs calls stay same-origin, so the CORS and redirect-URI setup
# keeps one host.

variable "name_prefix" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "origins" {
  description = "Origin host names by route: web, api, realtime, yjs."
  type = object({
    web      = string
    api      = string
    realtime = string
    yjs      = string
  })
}

variable "enabled" {
  description = "Create Front Door. False creates nothing and returns null outputs."
  type        = bool
  default     = true
}

variable "tags" {
  type = map(string)
}

locals {
  routes = {
    web = {
      patterns     = ["/*"]
      probe_path   = "/index.html"
      probe_method = "HEAD"
      cache        = true
    }
    api = {
      patterns     = ["/api/*"]
      probe_path   = "/api/health"
      probe_method = "GET"
      cache        = false
    }
    realtime = {
      patterns     = ["/client/*"]
      probe_path   = "/api/health"
      probe_method = "GET"
      cache        = false
    }
    yjs = {
      patterns     = ["/yjs/*"]
      probe_path   = "/healthz"
      probe_method = "GET"
      cache        = false
    }
  }
}

resource "azurerm_cdn_frontdoor_profile" "this" {
  count               = var.enabled ? 1 : 0
  name                = "${var.name_prefix}-afd"
  resource_group_name = var.resource_group_name
  sku_name            = "Premium_AzureFrontDoor"
  tags                = var.tags
}

resource "azurerm_cdn_frontdoor_endpoint" "this" {
  count                    = var.enabled ? 1 : 0
  name                     = "${var.name_prefix}-app"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this[0].id
  tags                     = var.tags
}

resource "azurerm_cdn_frontdoor_origin_group" "this" {
  for_each                 = var.enabled ? local.routes : {}
  name                     = each.key
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this[0].id
  session_affinity_enabled = false

  load_balancing {
    sample_size                 = 4
    successful_samples_required = 3
  }

  health_probe {
    protocol            = "Https"
    path                = each.value.probe_path
    request_type        = each.value.probe_method
    interval_in_seconds = 100
  }
}

resource "azurerm_cdn_frontdoor_origin" "this" {
  for_each                       = var.enabled ? local.routes : {}
  name                           = each.key
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.this[each.key].id
  enabled                        = true
  host_name                      = var.origins[each.key]
  origin_host_header             = var.origins[each.key]
  http_port                      = 80
  https_port                     = 443
  certificate_name_check_enabled = true
  priority                       = 1
  weight                         = 1000
}

resource "azurerm_cdn_frontdoor_route" "this" {
  for_each                      = var.enabled ? local.routes : {}
  name                          = each.key
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.this[0].id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.this[each.key].id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.this[each.key].id]

  patterns_to_match      = each.value.patterns
  supported_protocols    = each.key == "web" ? ["Http", "Https"] : ["Https"]
  https_redirect_enabled = each.key == "web"
  forwarding_protocol    = "HttpsOnly"
  link_to_default_domain = true

  dynamic "cache" {
    for_each = each.value.cache ? [1] : []
    content {
      query_string_caching_behavior = "IgnoreQueryString"
      compression_enabled           = true
      content_types_to_compress     = ["text/html", "text/css", "application/javascript", "application/json", "image/svg+xml"]
    }
  }
}

resource "azurerm_cdn_frontdoor_firewall_policy" "this" {
  count               = var.enabled ? 1 : 0
  name                = replace("${var.name_prefix}waf", "-", "")
  resource_group_name = var.resource_group_name
  sku_name            = azurerm_cdn_frontdoor_profile.this[0].sku_name
  enabled             = true
  mode                = "Prevention"

  managed_rule {
    type    = "Microsoft_DefaultRuleSet"
    version = "2.1"
    action  = "Block"
  }

  managed_rule {
    type    = "Microsoft_BotManagerRuleSet"
    version = "1.1"
    action  = "Block"
  }

  tags = var.tags
}

resource "azurerm_cdn_frontdoor_security_policy" "this" {
  count                    = var.enabled ? 1 : 0
  name                     = "${var.name_prefix}-waf"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this[0].id

  security_policies {
    firewall {
      cdn_frontdoor_firewall_policy_id = azurerm_cdn_frontdoor_firewall_policy.this[0].id

      association {
        domain {
          cdn_frontdoor_domain_id = azurerm_cdn_frontdoor_endpoint.this[0].id
        }
        patterns_to_match = ["/*"]
      }
    }
  }
}

output "endpoint_host_name" {
  value = one(azurerm_cdn_frontdoor_endpoint.this[*].host_name)
}

output "profile_resource_guid" {
  description = "Front Door ID that origins check in the X-Azure-FDID header."
  value       = one(azurerm_cdn_frontdoor_profile.this[*].resource_guid)
}
