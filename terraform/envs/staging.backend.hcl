# Usage: terraform init -backend-config=envs/staging.backend.hcl -backend-config="bucket=<STATE_BUCKET>"
key          = "devops-task/staging/terraform.tfstate"
region       = "us-east-1"
encrypt      = true
use_lockfile = true # S3-native state locking (Terraform >= 1.10), no DynamoDB table needed
