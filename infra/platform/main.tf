data "terraform_remote_state" "infra" {
  backend = "s3"
  config = {
    bucket                      = var.state_bucket
    key                         = var.infra_state_key
    region                      = "ru-1"
    endpoints                   = { s3 = "https://s3.ru-1.storage.selcloud.ru" }
    use_path_style              = true
    skip_region_validation      = true
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
    skip_metadata_api_check     = true
  }
}

data "selectel_mks_kubeconfig_v1" "primary" {
  cluster_id = data.terraform_remote_state.infra.outputs.primary_cluster_id
  project_id = data.terraform_remote_state.infra.outputs.project_id
  region     = data.terraform_remote_state.infra.outputs.primary_pool
}
data "selectel_mks_kubeconfig_v1" "backup" {
  count      = var.environment == "prod" ? 1 : 0
  cluster_id = data.terraform_remote_state.infra.outputs.backup_cluster_id
  project_id = data.terraform_remote_state.infra.outputs.project_id
  region     = data.terraform_remote_state.infra.outputs.backup_pool
}

provider "helm" {
  alias = "primary"
  kubernetes = {
    host                   = data.selectel_mks_kubeconfig_v1.primary.server
    cluster_ca_certificate = base64decode(data.selectel_mks_kubeconfig_v1.primary.cluster_ca_cert)
    client_certificate     = base64decode(data.selectel_mks_kubeconfig_v1.primary.client_cert)
    client_key             = base64decode(data.selectel_mks_kubeconfig_v1.primary.client_key)
  }
}
provider "helm" {
  alias = "backup"
  kubernetes = {
    host                   = var.environment == "prod" ? data.selectel_mks_kubeconfig_v1.backup[0].server : data.selectel_mks_kubeconfig_v1.primary.server
    cluster_ca_certificate = base64decode(var.environment == "prod" ? data.selectel_mks_kubeconfig_v1.backup[0].cluster_ca_cert : data.selectel_mks_kubeconfig_v1.primary.cluster_ca_cert)
    client_certificate     = base64decode(var.environment == "prod" ? data.selectel_mks_kubeconfig_v1.backup[0].client_cert : data.selectel_mks_kubeconfig_v1.primary.client_cert)
    client_key             = base64decode(var.environment == "prod" ? data.selectel_mks_kubeconfig_v1.backup[0].client_key : data.selectel_mks_kubeconfig_v1.primary.client_key)
  }
}

module "primary_addons" {
  source                 = "./modules/addons"
  providers              = { helm = helm.primary }
  environment            = var.environment
  gateway_ip             = data.terraform_remote_state.infra.outputs.primary_ingress_ip
  monitoring_values_file = "${path.module}/${var.monitoring_values_file}"
  istiod_values_file     = "${path.module}/istiod-values-${var.environment}.yaml"
  gateway_values_file    = "${path.module}/gateway-values-${var.environment}.yaml"
}
module "backup_addons" {
  count                  = var.environment == "prod" ? 1 : 0
  source                 = "./modules/addons"
  providers              = { helm = helm.backup }
  environment            = "prod"
  gateway_ip             = data.terraform_remote_state.infra.outputs.backup_ingress_ip
  monitoring_values_file = "${path.module}/monitoring-values-backup.yaml"
  istiod_values_file     = "${path.module}/istiod-values-prod.yaml"
  gateway_values_file    = "${path.module}/gateway-values-prod.yaml"
}
