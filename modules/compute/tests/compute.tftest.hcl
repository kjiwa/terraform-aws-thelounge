mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0", insecure_value = "ami-0123456789abcdef0" }
  }
}

variables {
  env                        = "prod"
  active                     = true
  subnet_id                  = "subnet-0123456789abcdef0"
  app_sg_id                  = "sg-0123456789abcdef0"
  ebs_volume_id              = "vol-0123456789abcdef0"
  ebs_volume_arn             = "arn:aws:ec2:us-east-1:123456789012:volume/vol-0123456789abcdef0"
  config_bucket_name         = "thelounge-delivery-123456789012"
  config_bucket_arn          = "arn:aws:s3:::thelounge-delivery-123456789012"
  rightsize_schedule         = "daily"
  rightsize_min_uptime_hours = 24
  region                     = "us-east-1"
  memory_mib                 = { min = 512, max = 2048 }
  alarm_topic_arn            = "arn:aws:sns:us-east-1:123456789012:thelounge-alerts"
  memory_floor_function_name = "thelounge-prod-memory-floor"
}

run "memory_bounds_reach_both_overrides" {
  command = plan

  assert {
    condition = alltrue([
      for override in aws_autoscaling_group.this.mixed_instances_policy[0].launch_template[0].override :
      override.instance_requirements[0].memory_mib[0].min == 512 && override.instance_requirements[0].memory_mib[0].max == 2048
    ])
    error_message = "Each override's memory_mib must start at the input's min and end at its max."
  }
}

run "overrides_allow_only_nano_through_small_of_their_architecture" {
  command = plan

  assert {
    condition = (
      aws_autoscaling_group.this.mixed_instances_policy[0].launch_template[0].override[0].instance_requirements[0].allowed_instance_types == toset(["t4g.nano", "t4g.micro", "t4g.small"])
      && aws_autoscaling_group.this.mixed_instances_policy[0].launch_template[0].override[1].instance_requirements[0].allowed_instance_types == toset(["t3.nano", "t3a.nano", "t3.micro", "t3a.micro", "t3.small", "t3a.small"])
    )
    error_message = "The overrides must allow only nano through small of the Graviton t4g family and the Nitro t3 and t3a families."
  }
}
