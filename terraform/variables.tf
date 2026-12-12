variable "project" {
  description = "Project name, used for naming and tagging."
  type        = string
  default     = "devops-task"
}

variable "environment" {
  description = "Deployment environment."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be \"staging\" or \"production\"."
  }
}

variable "aws_region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = "EC2 instance type (x86_64)."
  type        = string
  default     = "t3.micro"
}

variable "subnet_id" {
  description = "Optional subnet in the default VPC. Defaults to the first default subnet in an AZ offering instance_type."
  type        = string
  default     = null
}

variable "host_port" {
  description = "Port exposed on the instance."
  type        = number
  default     = 80
}

variable "app_port" {
  description = "Port the container listens on."
  type        = number
  default     = 8080
}

variable "allowed_cidrs" {
  description = "CIDR blocks allowed to reach host_port. Restrict this outside of demos."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days."
  type        = number
  default     = 14
}

variable "log_level" {
  description = "LOG_LEVEL passed to the container."
  type        = string
  default     = "INFO"
}

variable "ecr_repository_name" {
  description = "ECR repository created by terraform/bootstrap."
  type        = string
  default     = "devops-task"
}

variable "initial_image" {
  description = "Optional full image URI to run at first boot. Leave empty to wait for the first CI deploy."
  type        = string
  default     = ""
}
