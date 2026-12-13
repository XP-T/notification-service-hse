locals {
  name    = "notifications-${var.environment}"
  is_prod = var.environment == "prod"
}

resource "openstack_networking_network_v2" "primary" {
  provider       = openstack.primary
  name           = "${local.name}-moscow"
  admin_state_up = true
}
resource "openstack_networking_subnet_v2" "primary" {
  provider   = openstack.primary
  name       = "${local.name}-moscow"
  network_id = openstack_networking_network_v2.primary.id
  cidr       = "172.20.0.0/20"
  ip_version = 4
  allocation_pool {
    start = "172.20.0.10"
    end   = "172.20.15.250"
  }
}
data "openstack_networking_network_v2" "primary_external" {
  provider = openstack.primary
  external = true
}
resource "openstack_networking_router_v2" "primary" {
  provider            = openstack.primary
  name                = "${local.name}-moscow"
  external_network_id = data.openstack_networking_network_v2.primary_external.id
}
resource "openstack_networking_router_interface_v2" "primary" {
  provider  = openstack.primary
  router_id = openstack_networking_router_v2.primary.id
  subnet_id = openstack_networking_subnet_v2.primary.id
}

resource "openstack_networking_network_v2" "backup" {
  count          = local.is_prod ? 1 : 0
  provider       = openstack.backup
  name           = "${local.name}-spb"
  admin_state_up = true
}
resource "openstack_networking_subnet_v2" "backup" {
  count      = local.is_prod ? 1 : 0
  provider   = openstack.backup
  name       = "${local.name}-spb"
  network_id = openstack_networking_network_v2.backup[0].id
  cidr       = "172.21.0.0/20"
  ip_version = 4
  allocation_pool {
    start = "172.21.0.10"
    end   = "172.21.15.250"
  }
}
data "openstack_networking_network_v2" "backup_external" {
  count    = local.is_prod ? 1 : 0
  provider = openstack.backup
  external = true
}
resource "openstack_networking_router_v2" "backup" {
  count               = local.is_prod ? 1 : 0
  provider            = openstack.backup
  name                = "${local.name}-spb"
  external_network_id = data.openstack_networking_network_v2.backup_external[0].id
}
resource "openstack_networking_router_interface_v2" "backup" {
  count     = local.is_prod ? 1 : 0
  provider  = openstack.backup
  router_id = openstack_networking_router_v2.backup[0].id
  subnet_id = openstack_networking_subnet_v2.backup[0].id
}

data "selectel_mks_kube_versions_v1" "primary" {
  project_id = var.project_id
  region     = var.primary_pool
}
resource "selectel_mks_cluster_v1" "primary" {
  name                              = "${local.name}-moscow"
  project_id                        = var.project_id
  region                            = var.primary_pool
  kube_version                      = data.selectel_mks_kube_versions_v1.primary.latest_version
  cluster_type                      = local.is_prod ? "HIGH_AVAILABILITY_MULTI_AZ" : "BASIC"
  enable_patch_version_auto_upgrade = local.is_prod
  cni_type                          = "CALICO"
  network_id                        = openstack_networking_network_v2.primary.id
  subnet_id                         = openstack_networking_subnet_v2.primary.id
  depends_on                        = [openstack_networking_router_interface_v2.primary]
}
resource "selectel_mks_nodegroup_v1" "primary" {
  for_each                     = toset(var.primary_zones)
  cluster_id                   = selectel_mks_cluster_v1.primary.id
  project_id                   = var.project_id
  region                       = var.primary_pool
  availability_zone            = each.value
  nodes_count                  = var.nodes_per_zone
  cpus                         = var.node_cpus
  ram_mb                       = var.node_ram_mb
  volume_gb                    = 100
  volume_type                  = "universal2.${each.value}"
  install_nvidia_device_plugin = false
  preemptible                  = false
}
data "selectel_mks_kube_versions_v1" "backup" {
  count      = local.is_prod ? 1 : 0
  project_id = var.project_id
  region     = var.backup_pool
}
resource "selectel_mks_cluster_v1" "backup" {
  count        = local.is_prod ? 1 : 0
  name         = "${local.name}-spb"
  project_id   = var.project_id
  region       = var.backup_pool
  kube_version = data.selectel_mks_kube_versions_v1.backup[0].latest_version
  cluster_type = "HIGH_AVAILABILITY"
  cni_type     = "CALICO"
  network_id   = openstack_networking_network_v2.backup[0].id
  subnet_id    = openstack_networking_subnet_v2.backup[0].id
  depends_on   = [openstack_networking_router_interface_v2.backup]
}
resource "selectel_mks_nodegroup_v1" "backup" {
  count                        = local.is_prod ? 1 : 0
  cluster_id                   = selectel_mks_cluster_v1.backup[0].id
  project_id                   = var.project_id
  region                       = var.backup_pool
  availability_zone            = var.backup_zone
  nodes_count                  = var.nodes_per_zone * length(var.primary_zones)
  cpus                         = var.node_cpus
  ram_mb                       = var.node_ram_mb
  volume_gb                    = 100
  volume_type                  = "universal2.${var.backup_zone}"
  install_nvidia_device_plugin = false
  preemptible                  = false
}

data "selectel_dbaas_datastore_type_v1" "primary" {
  project_id = var.project_id
  region     = var.primary_pool
  filter {
    engine  = "postgresql"
    version = "16"
  }
}
resource "selectel_dbaas_postgresql_datastore_v1" "primary" {
  name                  = "${local.name}-moscow-db"
  project_id            = var.project_id
  region                = var.primary_pool
  type_id               = data.selectel_dbaas_datastore_type_v1.primary.datastore_types[0].id
  subnet_id             = openstack_networking_subnet_v2.primary.id
  node_count            = local.is_prod ? 3 : 1
  backup_retention_days = local.is_prod ? 7 : 1
  flavor {
    vcpus     = var.db_vcpus
    ram       = var.db_ram_mb
    disk      = var.db_disk_gb
    disk_type = "network-ultra"
  }
}
resource "selectel_dbaas_user_v1" "primary" {
  project_id   = var.project_id
  region       = var.primary_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.primary.id
  name         = "notifications"
  password     = var.db_password
}
resource "selectel_dbaas_postgresql_database_v1" "primary" {
  project_id   = var.project_id
  region       = var.primary_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.primary.id
  owner_id     = selectel_dbaas_user_v1.primary.id
  name         = "notifications"
}

data "selectel_dbaas_datastore_type_v1" "backup" {
  count      = local.is_prod ? 1 : 0
  project_id = var.project_id
  region     = var.backup_pool
  filter {
    engine  = "postgresql"
    version = "16"
  }
}
resource "selectel_dbaas_postgresql_datastore_v1" "backup" {
  count                 = local.is_prod ? 1 : 0
  name                  = "${local.name}-spb-db"
  project_id            = var.project_id
  region                = var.backup_pool
  type_id               = data.selectel_dbaas_datastore_type_v1.backup[0].datastore_types[0].id
  subnet_id             = openstack_networking_subnet_v2.backup[0].id
  node_count            = 2
  backup_retention_days = 7
  flavor {
    vcpus     = var.db_vcpus
    ram       = var.db_ram_mb
    disk      = var.db_disk_gb
    disk_type = "network-ultra"
  }
}
resource "selectel_dbaas_user_v1" "backup" {
  count        = local.is_prod ? 1 : 0
  project_id   = var.project_id
  region       = var.backup_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.backup[0].id
  name         = "notifications"
  password     = var.db_password
}
resource "selectel_dbaas_postgresql_database_v1" "backup" {
  count        = local.is_prod ? 1 : 0
  project_id   = var.project_id
  region       = var.backup_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.backup[0].id
  owner_id     = selectel_dbaas_user_v1.backup[0].id
  name         = "notifications"
}

resource "selectel_dbaas_firewall_v1" "primary" {
  project_id   = var.project_id
  region       = var.primary_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.primary.id
  ips = local.is_prod ? [
    openstack_networking_subnet_v2.primary.cidr,
    openstack_networking_subnet_v2.backup[0].cidr
  ] : [openstack_networking_subnet_v2.primary.cidr]
}

resource "selectel_dbaas_firewall_v1" "backup" {
  count        = local.is_prod ? 1 : 0
  project_id   = var.project_id
  region       = var.backup_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.backup[0].id
  ips = [
    openstack_networking_subnet_v2.primary.cidr,
    openstack_networking_subnet_v2.backup[0].cidr
  ]
}

resource "selectel_dbaas_postgresql_logical_replication_slot_v1" "dr" {
  count        = local.is_prod ? 1 : 0
  project_id   = var.project_id
  region       = var.primary_pool
  datastore_id = selectel_dbaas_postgresql_datastore_v1.primary.id
  database_id  = selectel_dbaas_postgresql_database_v1.primary.id
  name         = "notifications_dr"
}

resource "selectel_vpc_floatingip_v2" "primary_gateway" {
  project_id = var.project_id
  region     = var.primary_pool
}
resource "selectel_vpc_floatingip_v2" "backup_gateway" {
  count      = local.is_prod ? 1 : 0
  project_id = var.project_id
  region     = var.backup_pool
}

data "selectel_global_router_zone_v1" "primary" {
  count   = local.is_prod ? 1 : 0
  name    = var.primary_pool
  service = "vpc"
}
data "selectel_global_router_zone_v1" "backup" {
  count   = local.is_prod ? 1 : 0
  name    = var.backup_pool
  service = "vpc"
}
resource "selectel_global_router_router_v1" "dr" {
  count = local.is_prod ? 1 : 0
  name  = "${local.name}-dr"
}
resource "selectel_global_router_vpc_network_v1" "primary" {
  count         = local.is_prod ? 1 : 0
  name          = "${local.name}-moscow"
  router_id     = selectel_global_router_router_v1.dr[0].id
  zone_id       = data.selectel_global_router_zone_v1.primary[0].id
  os_network_id = openstack_networking_network_v2.primary.id
  project_id    = var.project_id
}
resource "selectel_global_router_vpc_subnet_v1" "primary" {
  count        = local.is_prod ? 1 : 0
  name         = "${local.name}-moscow"
  network_id   = selectel_global_router_vpc_network_v1.primary[0].id
  os_subnet_id = openstack_networking_subnet_v2.primary.id
  cidr         = openstack_networking_subnet_v2.primary.cidr
  gateway      = "172.20.0.2"
}
resource "selectel_global_router_vpc_network_v1" "backup" {
  count         = local.is_prod ? 1 : 0
  name          = "${local.name}-spb"
  router_id     = selectel_global_router_router_v1.dr[0].id
  zone_id       = data.selectel_global_router_zone_v1.backup[0].id
  os_network_id = openstack_networking_network_v2.backup[0].id
  project_id    = var.project_id
}
resource "selectel_global_router_vpc_subnet_v1" "backup" {
  count        = local.is_prod ? 1 : 0
  name         = "${local.name}-spb"
  network_id   = selectel_global_router_vpc_network_v1.backup[0].id
  os_subnet_id = openstack_networking_subnet_v2.backup[0].id
  cidr         = openstack_networking_subnet_v2.backup[0].cidr
  gateway      = "172.21.0.2"
}

resource "openstack_networking_subnet_route_v2" "to_backup" {
  count            = local.is_prod ? 1 : 0
  provider         = openstack.primary
  subnet_id        = openstack_networking_subnet_v2.primary.id
  destination_cidr = openstack_networking_subnet_v2.backup[0].cidr
  next_hop         = selectel_global_router_vpc_subnet_v1.primary[0].gateway
  depends_on       = [selectel_global_router_vpc_subnet_v1.backup]
}

resource "openstack_networking_subnet_route_v2" "to_primary" {
  count            = local.is_prod ? 1 : 0
  provider         = openstack.backup
  subnet_id        = openstack_networking_subnet_v2.backup[0].id
  destination_cidr = openstack_networking_subnet_v2.primary.cidr
  next_hop         = selectel_global_router_vpc_subnet_v1.backup[0].gateway
  depends_on       = [selectel_global_router_vpc_subnet_v1.primary]
}
