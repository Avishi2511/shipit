output "instance_public_ip" {
  description = "Public IP of the ShipIt instance (HTTP on port 80)."
  value       = aws_instance.app.public_ip
}

output "instance_id" {
  description = "EC2 instance ID (set as the INSTANCE_ID GitHub variable)."
  value       = aws_instance.app.id
}

output "ecr_repository_url" {
  description = "ECR repository URL."
  value       = aws_ecr_repository.app.repository_url
}

output "ecr_repository_name" {
  description = "ECR repository name (set as the ECR_REPOSITORY GitHub variable)."
  value       = aws_ecr_repository.app.name
}

output "github_actions_role_arn" {
  description = "IAM role ARN for GitHub Actions (set as the AWS_ROLE_ARN GitHub variable)."
  value       = aws_iam_role.github.arn
}

output "aws_region" {
  description = "Region (set as the AWS_REGION GitHub variable)."
  value       = var.aws_region
}
