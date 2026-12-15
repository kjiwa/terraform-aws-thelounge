module "dns" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/dns?ref=1cf2fdf8d2dd68dae66f18bd45818cb0f0c8e516" # v0.13.0

  name_prefix = "thelounge"
  domains     = { (var.domain_name) = {} }
}

module "thelounge" {
  source = "../.."
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  domain_name = var.domain_name
  zone_id     = module.dns.zone_ids[var.domain_name]
  alert_email = var.alert_email
}

module "audit" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/audit?ref=1cf2fdf8d2dd68dae66f18bd45818cb0f0c8e516" # v0.13.0

  name_prefix            = "thelounge"
  metric_namespace       = "TheLoungeAudit"
  alert_email            = var.alert_email
  kms_encryption_enabled = false

  log_source_buckets = [{
    name = module.thelounge.delivery_bucket
    arn  = module.thelounge.delivery_bucket_arn
  }]
}

module "finops" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/finops?ref=1cf2fdf8d2dd68dae66f18bd45818cb0f0c8e516" # v0.13.0

  name_prefix = "thelounge"
  alert_email = var.alert_email
}
