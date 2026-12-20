# --- Edge protection (plan-only; gate: cloud) ---
# WAF policy in Prevention mode with the OWASP managed rule set and a per-client
# rate limit. Attach it to Application Gateway or Front Door at deployment time.
# Egress to Azure PaaS uses the private endpoints in main.tf; no public IPs or NAT here.

resource "azurerm_web_application_firewall_policy" "edge" {
  count = var.waf_enabled ? 1 : 0

  name                = "waf-${var.instance_name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags

  policy_settings {
    enabled                     = true
    mode                        = var.waf_mode
    request_body_check          = true
    file_upload_limit_in_mb     = 100
    max_request_body_size_in_kb = 128
  }

  managed_rules {
    managed_rule_set {
      type    = "OWASP"
      version = "3.2"
    }
  }

  custom_rules {
    name      = "RateLimitPerClient"
    priority  = 10
    rule_type = "RateLimitRule"
    action    = "Block"

    rate_limit_duration  = "OneMin"
    rate_limit_threshold = var.waf_rate_limit_per_minute
    group_rate_limit_by  = "ClientAddr"

    match_conditions {
      operator           = "IPMatch"
      negation_condition = true

      match_variables {
        variable_name = "RemoteAddr"
      }

      match_values = ["127.0.0.1/32"]
    }
  }
}
