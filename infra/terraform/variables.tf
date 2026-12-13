variable "account_id" { type = string }
variable "project_id" { type = string }
variable "service_user" { type = string }
variable "service_password" {
  type      = string
  sensitive = true
}
variable "db_password" {
  type      = string
  sensitive = true
}
variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}
variable "primary_pool" { type = string }
variable "primary_zones" { type = list(string) }
variable "backup_pool" { type = string }
variable "backup_zone" { type = string }
variable "nodes_per_zone" { type = number }
variable "node_cpus" { type = number }
variable "node_ram_mb" { type = number }
variable "db_vcpus" { type = number }
variable "db_ram_mb" { type = number }
variable "db_disk_gb" { type = number }
