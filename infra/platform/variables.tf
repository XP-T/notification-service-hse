variable "account_id" { type = string }
variable "service_user" { type = string }
variable "service_password" {
  type      = string
  sensitive = true
}
variable "auth_pool" { type = string }
variable "environment" { type = string }
variable "state_bucket" { type = string }
variable "infra_state_key" { type = string }
variable "monitoring_values_file" { type = string }
