variable "name_prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "address_space" {
  type = string
}

variable "function_app_names" {
  description = "Function apps that each get their own delegated /26 subnet (at most four)."
  type        = list(string)

  validation {
    condition     = length(var.function_app_names) <= 4
    error_message = "The function subnet range holds four /26 subnets."
  }
}

variable "tags" {
  type = map(string)
}
