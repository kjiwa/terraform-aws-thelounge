locals {
  name_prefix = "thelounge"
}

module "data_volume" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/data-volume?ref=1cf2fdf8d2dd68dae66f18bd45818cb0f0c8e516" # v0.13.0

  name_prefix   = local.name_prefix
  az            = var.az
  size_gib      = var.data_volume_size_gb
  snapshot_id   = var.data_volume_snapshot_id
  backup        = var.backup
  backup_region = var.backup_region
}
