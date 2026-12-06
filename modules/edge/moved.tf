# Adopts the resources the edge module held before keel's vpc-origin-repoint
# owned them; kept so callers that have not applied the move still upgrade.

moved {
  from = aws_cloudfront_vpc_origin.this[0]
  to   = module.repoint[0].aws_cloudfront_vpc_origin.this["chat"]
}

moved {
  from = aws_cloudfront_vpc_origin.status[0]
  to   = module.repoint[0].aws_cloudfront_vpc_origin.this["status"]
}

moved {
  from = aws_ssm_parameter.vpc_origin_chat[0]
  to   = module.repoint[0].aws_ssm_parameter.this["chat"]
}

moved {
  from = aws_ssm_parameter.vpc_origin_status[0]
  to   = module.repoint[0].aws_ssm_parameter.this["status"]
}

moved {
  from = aws_lambda_function.repoint[0]
  to   = module.repoint[0].aws_lambda_function.this
}

moved {
  from = aws_cloudwatch_log_group.repoint[0]
  to   = module.repoint[0].aws_cloudwatch_log_group.this
}

moved {
  from = aws_cloudwatch_event_rule.repoint[0]
  to   = module.repoint[0].aws_cloudwatch_event_rule.this
}

moved {
  from = aws_cloudwatch_event_target.repoint[0]
  to   = module.repoint[0].aws_cloudwatch_event_target.this
}

moved {
  from = aws_cloudwatch_event_rule.repoint_instance_running[0]
  to   = module.repoint[0].aws_cloudwatch_event_rule.instance_running
}

moved {
  from = aws_cloudwatch_event_target.repoint_instance_running[0]
  to   = module.repoint[0].aws_cloudwatch_event_target.instance_running
}

moved {
  from = aws_lambda_permission.repoint[0]
  to   = module.repoint[0].aws_lambda_permission.this
}

moved {
  from = aws_lambda_permission.repoint_instance_running[0]
  to   = module.repoint[0].aws_lambda_permission.instance_running
}

moved {
  from = aws_iam_role.repoint[0]
  to   = module.repoint[0].aws_iam_role.this
}

moved {
  from = aws_iam_role_policy.repoint[0]
  to   = module.repoint[0].aws_iam_role_policy.this
}
