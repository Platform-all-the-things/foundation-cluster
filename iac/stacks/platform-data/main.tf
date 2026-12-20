module "managed_postgres" {
  source = "../../modules/managed-postgres"

  environment               = var.environment
  org_profile               = var.org_profile
  org_owner                 = var.org_owner
  instance_name             = var.postgres_instance_name
  region                    = var.region
  postgres_version          = var.postgres_version
  private_network_self_link = var.private_network_self_link
  ssl_mode                  = var.postgres_ssl_mode
  public_ipv4_enabled       = var.postgres_public_ipv4_enabled
  deletion_protection       = var.postgres_deletion_protection
  databases                 = var.postgres_databases
}

module "object_storage" {
  source = "../../modules/object-storage"

  environment                 = var.environment
  org_profile                 = var.org_profile
  org_owner                   = var.org_owner
  bucket_name                 = var.storage_bucket_name
  location                    = upper(var.region)
  public_access_prevention    = var.storage_public_access_prevention
  uniform_bucket_level_access = var.storage_uniform_bucket_level_access
  retention_days              = var.storage_retention_days
  force_destroy               = var.storage_force_destroy
}
