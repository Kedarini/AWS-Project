locals {
  name = "k8s-homelab"
  azs  = slice(data.aws_availability_zones.available.names, 0, 2)
}

data "aws_availability_zones" "available" {
  state = "available"
}
variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "k8s_version" {
  type    = string
  default = "1.37"
}
