variable "waf_enabled" {
  description = "Creates a regional WAFv2 web ACL (managed common rules plus per-IP rate limit)."
  type        = bool
  default     = true
}

variable "waf_rate_limit_per_5min" {
  description = "Requests per source IP per 5 minutes before the WAF blocks."
  type        = number
  default     = 2000

  validation {
    condition     = var.waf_rate_limit_per_5min >= 100 && var.waf_rate_limit_per_5min <= 20000000
    error_message = "waf_rate_limit_per_5min must be between 100 and 20000000."
  }
}

variable "waf_associated_resource_arns" {
  description = "ALB or API Gateway ARNs the web ACL protects."
  type        = list(string)
  default     = []
}

variable "private_endpoint_services" {
  description = "AWS services reached over PrivateLink interface endpoints."
  type        = list(string)
  default     = ["ecr.api", "ecr.dkr", "sts", "logs", "kms"]
}

variable "allow_internet_egress" {
  description = "Public internet egress (NAT or internet gateway). Must remain false; use private endpoints."
  type        = bool
  default     = false

  validation {
    condition     = var.allow_internet_egress == false
    error_message = "allow_internet_egress must be false; egress goes through private endpoints."
  }
}
