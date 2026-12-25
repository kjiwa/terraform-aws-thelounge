# Recorder (canary, alerts topic, episodes and Spot logs, change log) lives in
# the status-page core; backup alerts and the disk alarm in its host-alarms
# module.
locals {
  # rightsize and backup are attributed from SSM markers this stack never writes.
  # A forced AMI refresh is attributed from the updater's own marker (var.markers).
  planned_causes = ["deploy", "instance-refresh", "capacity-change"]
}

module "availability" {
  source = "git::https://github.com/kjiwa/terraform-aws-status-page.git//modules/availability?ref=d8fb6e77fc86f484c7f8038b3dadcacdb218ac49" # v0.17.0

  name_prefix      = "thelounge"
  metric_namespace = "TheLounge"
  primary_domain   = var.primary_domain
  asg_name         = var.asg_name
  alert_email      = var.alert_email
  active           = var.active
  planned_causes   = local.planned_causes
  markers          = var.markers

  # Named by the sibling module rather than referenced: the alarm's actions
  # use this module's topic, so a resource reference would be a cycle.
  alarm_publishers = module.host_alarms.alarm_names
}

module "host_alarms" {
  source = "git::https://github.com/kjiwa/terraform-aws-status-page.git//modules/host-alarms?ref=d8fb6e77fc86f484c7f8038b3dadcacdb218ac49" # v0.17.0

  name_prefix                       = "thelounge"
  metric_namespace                  = "TheLounge"
  alarm_topic_arn                   = module.availability.sns_topic_arn
  episodes_log_group_name           = module.availability.episodes_log_group_name
  spot_interruptions_log_group_name = module.availability.spot_interruptions_log_group_name
  backup_enabled                    = var.backup_enabled

  # The instance publishes DiskUsedPercent every hour; twice that so a
  # drifting timer never leaves an empty bucket.
  disk_alarm_used_percent   = var.disk_alarm_used_percent
  disk_alarm_period_seconds = 7200
}
