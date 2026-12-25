locals {
  name_prefix = "thelounge"
}

module "data_volume" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/data-volume?ref=003512351ff3cc0b5c78aa50cc2b08d2f469115f" # v0.14.0

  name_prefix   = local.name_prefix
  az            = var.az
  size_gib      = var.data_volume_size_gb
  snapshot_id   = var.data_volume_snapshot_id
  backup        = var.backup
  backup_region = var.backup_region
}
