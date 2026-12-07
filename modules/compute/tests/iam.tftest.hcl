mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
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

run "instance_may_write_only_the_deploy_acknowledgement" {
  command = plan

  assert {
    condition = length([
      for s in data.aws_iam_policy_document.instance.statement : s
      if contains(s.actions, "s3:PutObject")
    ]) == 1
    error_message = "Exactly one statement may grant s3:PutObject."
  }
  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.instance.statement :
      s.resources == toset(["arn:aws:s3:::thelounge-delivery-123456789012/deployed/*"])
      if contains(s.actions, "s3:PutObject")
    ])
    error_message = "s3:PutObject must be scoped to exactly the bucket's deployed/* prefix."
  }
}

run "instance_may_read_the_deploy_acknowledgement_it_writes" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.instance.statement :
      contains(s.actions, "s3:GetObject") && contains(s.actions, "s3:PutObject")
      && s.resources == toset(["arn:aws:s3:::thelounge-delivery-123456789012/deployed/*"])
    ])
    error_message = "converge reads the acknowledgement to skip rewriting it, so deployed/* needs s3:GetObject beside s3:PutObject."
  }
}

run "instance_may_call_every_api_the_rightsize_check_makes" {
  command = plan

  assert {
    condition = alltrue([
      for action in [
        "autoscaling:DescribeAutoScalingGroups",
        "ec2:GetInstanceTypesFromInstanceRequirements",
        "ec2:DescribeSpotPriceHistory",
        "ec2:GetSpotPlacementScores",
      ] :
      anytrue([
        for s in data.aws_iam_policy_document.instance.statement :
        contains(s.actions, action) && s.effect == "Allow" && s.resources == toset(["*"])
      ])
    ])
    error_message = "The instance policy must allow every API scripts/keel/rightsize-check.sh calls: autoscaling:DescribeAutoScalingGroups, ec2:GetInstanceTypesFromInstanceRequirements, ec2:DescribeSpotPriceHistory, ec2:GetSpotPlacementScores."
  }
}

run "instance_env_exports_the_asg_name" {
  command = plan

  assert {
    condition     = strcontains(base64decode(aws_launch_template.this["arm64"].user_data), "readonly ASG_NAME=\"thelounge-prod\"") && strcontains(base64decode(aws_launch_template.this["arm64"].user_data), "export ASG_NAME=$ASG_NAME")
    error_message = "user_data must export ASG_NAME (the ASG's name) through instance.env for the rightsize check."
  }
}

run "instance_may_mark_only_its_own_group_unhealthy" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.instance.statement :
      contains(s.actions, "autoscaling:SetInstanceHealth") && s.effect == "Allow"
      && s.resources == toset(["arn:aws:autoscaling:us-east-1:123456789012:autoScalingGroup:*:autoScalingGroupName/thelounge-prod"])
    ])
    error_message = "The spot drain marks the instance Unhealthy; SetInstanceHealth must be scoped to this stack's group."
  }
}

run "instance_env_exports_the_data_volume_id" {
  command = plan

  assert {
    condition     = strcontains(base64decode(aws_launch_template.this["arm64"].user_data), "export EBS_VOLUME_ID=$EBS_VOLUME_ID")
    error_message = "The spot drain detaches the data volume by the ID instance.env exports."
  }
}

run "fit_watchdog_grants_are_scoped_to_the_function_and_topic" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.instance.statement :
      s.actions == toset(["lambda:InvokeFunction"]) && s.effect == "Allow"
      && s.resources == toset(["arn:aws:lambda:us-east-1:123456789012:function:thelounge-prod-memory-floor"])
    ])
    error_message = "InvokeFunction must name the memory-floor function only."
  }
  assert {
    condition = !anytrue([
      for s in data.aws_iam_policy_document.instance.statement :
      anytrue([for a in s.actions : contains(["autoscaling:UpdateAutoScalingGroup", "ec2:RunInstances", "iam:PassRole"], a)])
    ])
    error_message = "The instance must not update the group, launch instances or pass roles; the function does."
  }
  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.instance.statement :
      s.actions == toset(["sns:Publish"]) && s.effect == "Allow"
      && s.resources == toset(["arn:aws:sns:us-east-1:123456789012:thelounge-alerts"])
    ])
    error_message = "sns:Publish must name the alerts topic only."
  }
}

run "instance_env_exports_the_fit_watchdog_settings" {
  command = plan

  assert {
    condition = alltrue([
      for line in [
        "export MEMORY_MIB_MIN=$MEMORY_MIB_MIN", "export MEMORY_MIB_MAX=$MEMORY_MIB_MAX",
        "export ALARM_TOPIC_ARN=$ALARM_TOPIC_ARN", "export MEMORY_FLOOR_FUNCTION=$MEMORY_FLOOR_FUNCTION",
        "readonly MEMORY_MIB_MAX=\"2048\"", "readonly MEMORY_FLOOR_FUNCTION=\"thelounge-prod-memory-floor\"",
        "thelounge-fit-watchdog.timer",
      ] : strcontains(base64decode(aws_launch_template.this["arm64"].user_data), line)
    ])
    error_message = "user_data must export the settings the fit watchdog reads and enable its timer."
  }
}
