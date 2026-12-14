output "ec2_instance_id" {
  description = "ID of the deployed EC2 instance (used by GitHub Actions SSM deploy)"
  value       = aws_instance.app.id
}

output "ec2_public_ip" {
  description = "Public IPv4 address of the EC2 instance"
  value       = aws_instance.app.public_ip
}

output "app_health_url" {
  description = "Health endpoint URL for smoke testing"
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}/health"
}

output "ecr_repository_url" {
  description = "Amazon ECR repository URI"
  value       = aws_ecr_repository.app.repository_url
}

output "cloudwatch_log_group_name" {
  description = "CloudWatch Log Group receiving container JSON logs"
  value       = aws_cloudwatch_log_group.app.name
}

output "github_deploy_role_arn" {
  description = "IAM Role ARN assumed by GitHub Actions via OIDC"
  value       = var.enable_github_oidc ? aws_iam_role.github_deploy[0].arn : null
}
