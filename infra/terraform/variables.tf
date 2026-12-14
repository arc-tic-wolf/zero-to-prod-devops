variable "aws_region" {
  description = "AWS region to deploy infrastructure into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Base name used for tagging and resource naming"
  type        = string
  default     = "zero-to-prod-devops"
}

variable "environment" {
  description = "Deployment environment (staging or production)"
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be either 'staging' or 'production'."
  }
}

variable "instance_type" {
  description = "EC2 instance type (t3.micro / t2.micro are AWS Free Tier eligible)"
  type        = string
  default     = "t3.micro"
}

variable "app_port" {
  description = "Port exposed by the containerized web service"
  type        = number
  default     = 8080
}

variable "allowed_ingress_cidrs" {
  description = "CIDR blocks allowed to reach the application HTTP port"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "container_image" {
  description = "Initial container image URI to run on bootstrap (e.g. ECR or GHCR image:tag)"
  type        = string
  default     = "ghcr.io/arc-tic-wolf/zero-to-prod-devops:1.0.0"
}

variable "app_version" {
  description = "Application version injected via APP_VERSION env var"
  type        = string
  default     = "1.0.0"
}

variable "log_level" {
  description = "Application log level (DEBUG, INFO, WARNING, ERROR)"
  type        = string
  default     = "INFO"
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period in days"
  type        = number
  default     = 14
}

variable "github_repository" {
  description = "GitHub repository in owner/repo format for OIDC trust policy"
  type        = string
  default     = "arc-tic-wolf/zero-to-prod-devops"
}

variable "enable_github_oidc" {
  description = "Create GitHub Actions OIDC provider and least-privilege deploy role"
  type        = bool
  default     = true
}
