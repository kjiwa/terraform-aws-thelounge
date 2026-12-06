mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
  }
  mock_data "aws_instances" {
    defaults = { ids = ["i-0123456789abcdef0"] }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

mock_provider "archive" {}

override_resource {
  target          = aws_acm_certificate.this
  override_during = plan
  values = {
    arn = "arn:aws:acm:us-east-1:123456789012:certificate/mock"
    domain_validation_options = [{
      domain_name           = "irc.example.org"
      resource_record_name  = "_x.irc.example.org."
      resource_record_type  = "CNAME"
      resource_record_value = "_y.acm-validations.aws."
    }]
  }
}

override_resource {
  target          = aws_cloudfront_distribution.this
  override_during = plan
  values = {
    arn = "arn:aws:cloudfront::123456789012:distribution/EDIST"
    id  = "EDIST"
  }
}

variables {
  domain_name = "example.org"
  zone_id     = "Z0123456789"
  active      = true
  region      = "us-east-1"
  asg_name    = "thelounge-test"
}

run "repoint_is_created_by_default" {
  command = plan

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = length(module.repoint) == 1
    error_message = "The repoint module must exist unless enable_public_ipv4 is set."
  }
}

run "public_ipv4_escape_hatch_drops_the_repoint" {
  command = plan

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  variables {
    enable_public_ipv4   = true
    public_origin_domain = "ec2.example.org"
  }

  assert {
    condition     = length(module.repoint) == 0
    error_message = "enable_public_ipv4 must create no VPC origin or repoint Lambda."
  }
}
