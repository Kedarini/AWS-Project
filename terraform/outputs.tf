output "bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "cluster_name" {
  value = module.eks.cluster_name
}
