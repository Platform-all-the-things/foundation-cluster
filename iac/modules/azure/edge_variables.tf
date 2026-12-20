variable "waf_enabled" {
  description = "Creates a WAF policy (OWASP managed rules plus per-client rate limit)."
  type        = bool
  default     = true
}

variable "waf_mode" {
  description = "WAF mode. Must be Prevention; Detection only logs."
  type        = string
  default     = "Prevention"

  validation {
    condition     = var.waf_mode == "Prevention"
    error_message = "waf_mode must be Prevention."
  }
}

variable "waf_rate_limit_per_minute" {
  description = "Requests per client address per minute before the WAF blocks."
  type        = number
  default     = 600

  validation {
    condition     = var.waf_rate_limit_per_minute >= 10 && var.waf_rate_limit_per_minute <= 10000
    error_message = "waf_rate_limit_per_minute must be between 10 and 10000."
  }
}
