variable "aws_region" {
  description = "AWS Region for all resources (the project's selected Region)."
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "Name prefix and tag value for all resources."
  type        = string
  default     = "shipit"
}

variable "github_owner" {
  description = "GitHub user or organization that owns the repository."
  type        = string
  default     = "Avishi2511"
}

variable "github_repo" {
  description = "GitHub repository name allowed to assume the deploy role."
  type        = string
  default     = "shipit"
}

variable "github_owner_id" {
  description = "Numeric GitHub owner ID (gh api users/<owner> --jq .id). Used in the immutable OIDC subject."
  type        = number
  default     = 118925593
}

variable "github_repo_id" {
  description = "Numeric GitHub repository ID (gh api repos/<owner>/<repo> --jq .id). Used in the immutable OIDC subject."
  type        = number
  default     = 1485405244
}

variable "github_branch" {
  description = "Branch allowed to assume the deploy role."
  type        = string
  default     = "main"
}

variable "instance_type" {
  description = "EC2 instance type."
  type        = string
  default     = "t3.micro"
}

variable "root_volume_size" {
  description = "Root EBS volume size in GB."
  type        = number
  default     = 20
}
