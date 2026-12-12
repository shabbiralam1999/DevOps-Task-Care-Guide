# Usage: terraform init -backend-config=envs/production.backend.hcl -backend-config="bucket=<STATE_BUCKET>"
key          = "devops-task/production/terraform.tfstate"
region       = "us-east-1"
encrypt      = true
use_lockfile = true
