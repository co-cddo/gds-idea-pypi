// Emits everything the publish workflow and operators need - mirrors
// infra/stack.py's CfnOutputs (BucketName, DistributionId,
// DistributionDomainName, IndexUrl).

output "bucket_name" {
  description = "Name of the private S3 bucket holding the built index."
  value       = module.index_bucket.name
}

output "distribution_id" {
  description = "CloudFront distribution id, used to invalidate the cache on publish."
  value       = aws_cloudfront_distribution.index.id
}

output "distribution_domain_name" {
  description = "CloudFront distribution's own *.cloudfront.net domain name."
  value       = aws_cloudfront_distribution.index.domain_name
}

output "index_url" {
  description = "Public base URL of the /simple/ PEP 503 index."
  value       = "https://${local.domain_name}/simple/"
}

output "hosted_zone_id" {
  description = "Id of the dedicated hosted zone created for local.domain_name."
  value       = module.hosted_zone.hosted_zone_id
}
