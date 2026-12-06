# Instance lookup only runs while active: the ASG is scaled to zero while
# asleep, so there is nothing to find, and skipping the call keeps the
# locals below from ever indexing into a result that was never fetched.
data "aws_instances" "thelounge" {
  count = var.active && !var.enable_public_ipv4 ? 1 : 0

  filter {
    name   = "tag:aws:autoscaling:groupName"
    values = [var.asg_name]
  }

  instance_state_names = ["running"]
}

locals {
  # try() covers both cases where there's no real instance to target yet:
  # asleep (the data source above has count = 0) and active but the ASG
  # hasn't launched an instance (data source ran, ids came back empty).
  instance_id = try(data.aws_instances.thelounge[0].ids[0], null)
}

# Separate from aws_instances above because the plural data source only
# exposes ids/private_ips/public_ips, not the private DNS hostname the
# distribution's origin domain_name needs.
data "aws_instance" "thelounge" {
  count = local.instance_id != null ? 1 : 0

  instance_id = local.instance_id
}

locals {
  # Fallback while there is no real instance yet; harmless because nothing
  # serves traffic through the VPC origin until one exists.
  instance_private_dns = try(data.aws_instance.thelounge[0].private_dns, "unset.invalid")
}
