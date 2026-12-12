output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}

output "ecr_repository" {
  value = aws_ecr_repository.app.name
}

output "github_actions_role_arn" {
  description = "Set this as the AWS_ROLE_ARN repository variable."
  value       = aws_iam_role.github_actions.arn
}
