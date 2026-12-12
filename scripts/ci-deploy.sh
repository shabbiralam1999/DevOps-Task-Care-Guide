#!/usr/bin/env bash
# Runs in GitHub Actions (OIDC credentials already configured).
# Finds the EC2 instance for ENVIRONMENT and runs /opt/app/deploy.sh on it through SSM.
# Fails the job if the remote deploy (smoke test + rollback) did not succeed.
set -euo pipefail

: "${IMAGE:?IMAGE is required}"
: "${ENVIRONMENT:?ENVIRONMENT is required}"
: "${AWS_REGION:?AWS_REGION is required}"
PROJECT="${PROJECT:-devops-task}"
TIMEOUT_SECONDS="${TIMEOUT_SECONDS:-600}"

instance_id="$(aws ec2 describe-instances --region "$AWS_REGION" \
  --filters "Name=tag:Project,Values=${PROJECT}" \
  "Name=tag:Environment,Values=${ENVIRONMENT}" \
  "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)"

if [[ -z "$instance_id" || "$instance_id" == "None" ]]; then
  echo "No running instance found for Project=${PROJECT} Environment=${ENVIRONMENT}" >&2
  exit 1
fi
echo "Deploying ${IMAGE} to ${instance_id} (${ENVIRONMENT})"

command_id="$(aws ssm send-command --region "$AWS_REGION" \
  --instance-ids "$instance_id" \
  --document-name AWS-RunShellScript \
  --comment "deploy ${IMAGE}" \
  --timeout-seconds 600 \
  --parameters "{\"commands\":[\"/opt/app/deploy.sh '${IMAGE}'\"]}" \
  --query 'Command.CommandId' --output text)"

deadline=$((SECONDS + TIMEOUT_SECONDS))
status="Pending"
while ((SECONDS < deadline)); do
  status="$(aws ssm get-command-invocation --region "$AWS_REGION" \
    --command-id "$command_id" --instance-id "$instance_id" \
    --query Status --output text 2>/dev/null || echo Pending)"
  case "$status" in
    Success | Failed | Cancelled | TimedOut) break ;;
  esac
  sleep 5
done

echo "----- remote stdout -----"
aws ssm get-command-invocation --region "$AWS_REGION" \
  --command-id "$command_id" --instance-id "$instance_id" \
  --query StandardOutputContent --output text || true
echo "----- remote stderr -----"
aws ssm get-command-invocation --region "$AWS_REGION" \
  --command-id "$command_id" --instance-id "$instance_id" \
  --query StandardErrorContent --output text || true

echo "Final SSM status: ${status}"
[[ "$status" == "Success" ]]
