terraform {
  backend "s3" {
    bucket       = "tfstate-623271127320-bucket"
    key          = "eks/terraform.tfstate"
    region       = var.region
    use_lockfile = true
  }
}
