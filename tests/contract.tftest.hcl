mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1", name = "us-east-1" }
  }
  mock_data "aws_instances" {
    defaults = { ids = ["i-0123456789abcdef0"] }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b"] }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1", name = "us-east-1" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "dns" {
  mock_data "dns_aaaa_record_set" {
    defaults = { addrs = ["2001:db8::1"] }
  }
}

override_resource {
  target          = module.edge.aws_acm_certificate.this
  override_during = plan
  values = {
    arn = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    domain_validation_options = [
      { domain_name = "irc.example.org", resource_record_name = "_a.irc.example.org.", resource_record_type = "CNAME", resource_record_value = "a.acm.example." },
    ]
  }
}

variables {
  domain_name = "example.org"
  zone_id     = "Z0000000000000TEST"
  alert_email = "ops@example.org"
}

run "defaults_plan_with_only_the_required_inputs" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = var.env == "prod" && var.thelounge_version == "4.5.2"
    error_message = "env and thelounge_version must default to prod and the tested release."
  }
  assert {
    condition     = length(var.thelounge_users) == 0 && var.hostname == "irc"
    error_message = "thelounge_users must default empty and hostname to irc."
  }
  assert {
    condition     = local.catchup_region == "us-east-1" && output.region == "us-east-1"
    error_message = "Regions must come from the default provider."
  }
  assert {
    condition     = length(module.status) == 0 && length(module.llm_gateway) == 0
    error_message = "The status page and catch-up gateway must be off by default."
  }
  assert {
    condition     = output.pipeline_name == "thelounge-delivery-prod" && output.asg_name == "thelounge-prod" && output.vault_name == "thelounge-backup" && output.url == "https://irc.example.org"
    error_message = "The outputs the operator scripts read must resolve at plan time."
  }
  assert {
    condition     = output.backup_mode == "local" && output.backup_role_name == "thelounge-backup" && output.backup_copy_vault_arn == null
    error_message = "A default deployment must report local backups and the backup role name."
  }
}

run "status_enabled_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    status = { enabled = true }
  }

  assert {
    condition     = length(module.status) == 1
    error_message = "status.enabled must instantiate the status module."
  }
}

run "status_disabled_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    status = { enabled = false }
  }

  assert {
    condition     = length(module.status) == 0
    error_message = "status.enabled = false must skip the status module."
  }
}

run "catchup_enabled_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    catchup = { enabled = true }
  }

  assert {
    condition     = length(module.llm_gateway) == 1 && contains(local.plugins, "thelounge-plugin-catchup@0.6.1")
    error_message = "catchup.enabled must add the gateway and the plugin."
  }
}

run "catchup_disabled_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    catchup = { enabled = false }
  }

  assert {
    condition     = length(module.llm_gateway) == 0 && length(local.plugins) == 0
    error_message = "catchup.enabled = false must add no gateway or plugin."
  }
}

run "backup_mode_local_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "local" }
  }

  assert {
    condition     = output.backup_mode == "local" && output.backup_role_name == "thelounge-backup"
    error_message = "backup.mode = local must report its mode and the backup role name."
  }
}

run "backup_mode_cross_region_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "cross_region" }
  }
}

run "backup_mode_cross_account_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "cross_account", account_id = "000000000000" }
  }

  assert {
    condition     = local.backup_dest_reader_role_arn == "arn:aws:iam::000000000000:role/thelounge-vault-reader"
    error_message = "cross_account must construct the destination reader role ARN."
  }
  assert {
    condition     = output.backup_mode == "cross_account" && output.backup_copy_vault_arn == "arn:aws:backup:us-east-2:000000000000:backup-vault:thelounge-backup"
    error_message = "cross_account must report the backup account's destination vault ARN."
  }
}

run "backup_mode_disabled_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "disabled" }
  }

  assert {
    condition     = contains(local.status_disabled_panels, "backups")
    error_message = "Disabled backups must hide the backups panel."
  }
  assert {
    condition     = output.backup_mode == "disabled" && output.backup_role_name == null
    error_message = "Disabled backups must report no backup role."
  }
}

run "rejects_invalid_alert_email" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    alert_email = "not-an-email"
  }
  expect_failures = [var.alert_email]
}

run "rejects_unknown_cpu_credits" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    cpu_credits = "burst"
  }
  expect_failures = [var.cpu_credits]
}

run "rejects_blank_rightsize_schedule" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    rightsize_schedule = " "
  }
  expect_failures = [var.rightsize_schedule]
}

run "rejects_fractional_rightsize_min_uptime" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    rightsize_min_uptime_hours = 0.5
  }
  expect_failures = [var.rightsize_min_uptime_hours]
}

run "rejects_unknown_backup_mode" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "tape" }
  }
  expect_failures = [var.backup]
}

run "rejects_cross_account_without_account_id" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "cross_account" }
  }
  expect_failures = [var.backup]
}

run "rejects_cross_account_with_null_account_id" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "cross_account", account_id = null }
  }
  expect_failures = [var.backup]
}

run "empty_account_id_outside_cross_account_plans" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "cross_region", account_id = "" }
  }
}

run "status_gets_null_vault_arns_outside_cross_account" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "local", account_id = "" }
    status = { enabled = true }
  }

  assert {
    condition     = length(module.status) == 1 && local.backup_dest_reader_role_arn == null && module.storage.backup_copy_vault_arn == null
    error_message = "The status module's copy_vault_arn and dest_reader_role_arn must be null, not an empty string, outside cross_account."
  }
}

run "rejects_disk_alarm_out_of_range" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    disk_alarm_used_percent = 100
  }
  expect_failures = [var.disk_alarm_used_percent]
}

run "rejects_unknown_catchup_provider" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    catchup = { provider = "openai" }
  }
  expect_failures = [var.catchup]
}

run "rejects_nonpositive_catchup_window" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    catchup = { max_window_hours = 0 }
  }
  expect_failures = [var.catchup]
}

run "rejects_status_bedrock_without_catchup" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    status = { enabled = true, bedrock = true }
  }
  expect_failures = [var.status]
}

run "rejects_pinned_config_key_port" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_config = { port = 9001 }
  }
  expect_failures = [var.thelounge_config]
}

run "rejects_pinned_config_key_host" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_config = { host = "0.0.0.0" }
  }
  expect_failures = [var.thelounge_config]
}

run "rejects_pinned_config_key_public" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_config = { public = true }
  }
  expect_failures = [var.thelounge_config]
}

run "rejects_pinned_config_key_reverseProxy" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_config = { reverseProxy = false }
  }
  expect_failures = [var.thelounge_config]
}

run "users_plan_without_printing_their_hashes" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_users = { "alice@example.org" = "hash-of-the-password" }
  }
  assert {
    condition     = issensitive(var.thelounge_users)
    error_message = "thelounge_users carries password hashes and must be sensitive."
  }
}

run "rejects_a_username_that_is_not_a_safe_file_name" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_users = { "../escape" = "hash-of-the-password" }
  }
  expect_failures = [var.thelounge_users]
}

run "config_objects_ship_the_vendored_rightsize_check" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = contains(keys(local.config_objects), "instance/keel-rightsize-check.sh")
    error_message = "The vendored keel rightsize check must ship in config_objects so converge installs it as keel-rightsize-check."
  }
}

run "unpinned_runs_the_ami_updater" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = length(module.ami_updater) == 1
    error_message = "ami_ids = null must run the AMI updater."
  }

  assert {
    condition     = keys(local.availability_markers) == ["ami_refresh"]
    error_message = "The updater's refresh-reason marker must reach the availability module."
  }
}

# A module's resources cannot be addressed from here, so these two hold the
# input; the rule that reads it is keel's to test.
run "ami_update_schedule_defaults_to_a_quiet_hour" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = var.ami_update_schedule == "cron(0 10 * * ? *)"
    error_message = "The AMI updater must run at 10:00 UTC by default."
  }
}

run "ami_update_schedule_accepts_another_time" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ami_update_schedule = "cron(30 12 * * ? *)"
  }

  assert {
    condition     = var.ami_update_schedule == "cron(30 12 * * ? *)" && length(module.ami_updater) == 1
    error_message = "ami_update_schedule must accept another time of day."
  }
}

run "pinned_runs_no_ami_updater" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ami_ids = { arm64 = "ami-0123456789abcdef0", x86_64 = "ami-0123456789abcdef0" }
  }

  assert {
    condition     = length(module.ami_updater) == 0
    error_message = "A pin must not run the AMI updater."
  }

  assert {
    condition     = length(local.availability_markers) == 0
    error_message = "A pin has no updater, so no marker may be passed."
  }
}

run "rejects_negative_ami_max_age" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ami_max_age_days = -1
  }

  expect_failures = [var.ami_max_age_days]
}

run "rejects_a_data_volume_outside_the_gp3_range" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    data_volume_size_gb = 0
  }

  expect_failures = [var.data_volume_size_gb]
}

run "rejects_a_fractional_data_volume" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    data_volume_size_gb = 8.5
  }

  expect_failures = [var.data_volume_size_gb]
}

run "ident_off_pins_no_identd" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = !contains(keys(local.thelounge_config_merged), "identd")
    error_message = "With ident off, config.js must not enable identd."
  }
}

run "ident_enabled_pins_identd" {
  command = plan
  providers = {
    dns           = dns
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ident = { enabled = true, servers = ["irc.example.net"] }
  }

  assert {
    condition     = local.thelounge_config_merged.identd.enable == true && local.thelounge_config_merged.identd.port == 113
    error_message = "ident.enabled must pin identd on port 113 in config.js."
  }
}

run "rejects_pinned_config_key_identd" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    thelounge_config = { identd = { enable = false } }
  }
  expect_failures = [var.thelounge_config]
}

run "rejects_ident_server_that_is_not_a_hostname" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ident = { enabled = true, servers = ["irc.example.net/24"] }
  }
  expect_failures = [var.ident]
}

run "ident_warns_on_an_email_style_account_name" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ident           = { enabled = true }
    thelounge_users = { "alice@example.org" = "hash-of-the-password" }
  }
  expect_failures = [check.ident_account_names]
}

run "ident_accepts_a_plain_account_name" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    ident           = { enabled = true }
    thelounge_users = { "alice" = "hash-of-the-password" }
  }
}

run "rejects_a_memory_bound_that_is_not_a_power_of_two" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    memory_mib = { min = 768, max = 2048 }
  }
  expect_failures = [var.memory_mib]
}

run "rejects_a_memory_floor_above_the_ceiling" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    memory_mib = { min = 4096, max = 2048 }
  }
  expect_failures = [var.memory_mib]
}

run "rejects_a_memory_ceiling_above_the_largest_allowed_type" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    memory_mib = { min = 512, max = 4096 }
  }
  expect_failures = [var.memory_mib]
}

run "memory_bounds_default_to_nano_through_small" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = var.memory_mib.min == 512 && var.memory_mib.max == 2048
    error_message = "The default bounds span t4g.nano to t4g.small."
  }
}

run "config_objects_ship_the_vendored_memory_fit_check_and_watchdog" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = alltrue([
      for key in ["instance/keel-memory-fit-check.sh", "instance/thelounge-fit-watchdog.sh", "instance/thelounge-fit-watchdog.service", "instance/thelounge-fit-watchdog.timer"] :
      contains(keys(local.config_objects), key)
    ])
    error_message = "The fit check and the watchdog's script and units must ship in config_objects."
  }
}

run "memory_floor_function_is_named_for_the_environment" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    env = "prod"
  }

  assert {
    condition     = local.memory_floor_function == "thelounge-prod-memory-floor"
    error_message = "The function name derives from the environment."
  }
}
