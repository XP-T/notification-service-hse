terraform {
  required_version = ">= 1.13.0"
  required_providers {
    selectel = {
      source  = "selectel/selectel"
      version = "~> 8.6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
  }
  backend "s3" {}
}

provider "selectel" {
  auth_url    = "https://cloud.api.selcloud.ru/identity/v3/"
  domain_name = var.account_id
  username    = var.service_user
  password    = var.service_password
  auth_region = var.auth_pool
}
