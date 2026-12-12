mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_vpc" {
    defaults = { id = "vpc-0123456789abcdef0" }
  }
  mock_data "aws_ec2_instance_type_offerings" {
    defaults = { locations = ["us-east-1a", "us-east-1b"] }
  }
  mock_data "aws_subnets" {
    defaults = { ids = ["subnet-0123456789abcdef0"] }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ecr_repository" {
    defaults = { arn = "arn:aws:ecr:us-east-1:123456789012:repository/devops-task" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

run "staging_plan" {
  command = plan

  variables {
    environment        = "staging"
    instance_type      = "t3.micro"
    log_retention_days = 7
    log_level          = "DEBUG"
  }

  assert {
    condition     = aws_cloudwatch_log_group.app.retention_in_days == 7
    error_message = "staging log retention should be 7 days"
  }
  assert {
    condition     = aws_instance.app.instance_type == "t3.micro"
    error_message = "staging should use t3.micro"
  }
  assert {
    condition     = aws_instance.app.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 must be enforced"
  }
  assert {
    condition     = aws_instance.app.root_block_device[0].encrypted == true
    error_message = "root volume must be encrypted"
  }
}

run "production_plan" {
  command = plan

  variables {
    environment        = "production"
    instance_type      = "t3.small"
    log_retention_days = 30
    log_level          = "INFO"
  }

  assert {
    condition     = aws_cloudwatch_log_group.app.retention_in_days == 30
    error_message = "production log retention should be 30 days"
  }
  assert {
    condition     = aws_instance.app.instance_type == "t3.small"
    error_message = "production should use t3.small"
  }
}
