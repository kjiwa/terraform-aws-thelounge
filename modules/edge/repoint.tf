# VPC origins, their id parameters and the Lambda that repoints them at the
# running instance.
module "repoint" {
  count  = var.enable_public_ipv4 ? 0 : 1
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/vpc-origin-repoint?ref=1cf2fdf8d2dd68dae66f18bd45818cb0f0c8e516" # v0.13.0

  name                  = "thelounge"
  region                = var.region
  distribution_id       = aws_cloudfront_distribution.this.id
  distribution_arn      = aws_cloudfront_distribution.this.arn
  asg_name              = var.asg_name
  vpc_origin_generation = var.vpc_origin_generation
  active                = var.active

  # The VPC origins exist before the environment ever sleeps, and waking is one
  # apply that scales the group up, so a plan with no instance must succeed.
  require_instance = false

  # The status facts API listens on 9001, beside The Lounge on 9000, because
  # there is no reverse proxy to split one origin into two paths.
  roles = {
    chat = {
      origin_id  = local.origin_id
      http_port  = 9000
      primary    = true
      ssm_suffix = "/chat"
    }
    status = {
      origin_id   = local.status_origin_id
      http_port   = 9001
      name_suffix = "-status"
      ssm_suffix  = "/status"
    }
  }
}
