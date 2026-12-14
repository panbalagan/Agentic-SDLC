variable "project_name" {
  type = string
}

variable "environment" {
  type = string
}

variable "suffix" {
  description = "Random suffix that makes global names unique."
  type        = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "serverless" {
  type = bool
}

variable "sandbox" {
  description = "Open Key Vault and data storage to public networks (Entra ID still required) and drop purge protection, for disposable CI-driven test deployments."
  type        = bool
}

variable "deployer_ip_ranges" {
  type = list(string)
}

variable "cors_allowed_origins" {
  description = "Origins allowed to upload to and download from the data account with SAS URLs."
  type        = list(string)
}

variable "private_endpoint_subnet_id" {
  type = string
}

variable "private_dns_zone_ids" {
  type = map(string)
}

variable "tags" {
  type = map(string)
}
