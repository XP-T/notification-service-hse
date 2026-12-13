terraform {
  required_version = ">= 1.13.0"
  required_providers {
    selectel = {
      source  = "selectel/selectel"
      version = "~> 8.6.0"
    }
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "3.4.0"
    }
  }
  backend "s3" {}
}
provider "selectel" {
  auth_url    = "https://cloud.api.selcloud.ru/identity/v3/"
  domain_name = var.account_id
  username    = var.service_user
  password    = var.service_password
  auth_region = var.primary_pool
}
provider "openstack" {
  alias       = "primary"
  auth_url    = "https://cloud.api.selcloud.ru/identity/v3"
  domain_name = var.account_id
  tenant_id   = var.project_id
  user_name   = var.service_user
  password    = var.service_password
  region      = var.primary_pool
}
provider "openstack" {
  alias       = "backup"
  auth_url    = "https://cloud.api.selcloud.ru/identity/v3"
  domain_name = var.account_id
  tenant_id   = var.project_id
  user_name   = var.service_user
  password    = var.service_password
  region      = var.backup_pool
}
