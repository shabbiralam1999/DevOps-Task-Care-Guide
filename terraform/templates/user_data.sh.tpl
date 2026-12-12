#!/bin/bash
set -euxo pipefail

dnf install -y docker
systemctl enable --now docker

mkdir -p /opt/app
cat > /opt/app/deploy.conf <<'CONF'
AWS_REGION=${aws_region}
ECR_REGISTRY=${ecr_registry}
LOG_GROUP=${log_group}
APP_ENV=${app_env}
LOG_LEVEL=${log_level}
HOST_PORT=${host_port}
APP_PORT=${app_port}
INSTANCE_NAME=${instance_name}
CONF

echo '${deploy_script_b64}' | base64 -d > /opt/app/deploy.sh
chmod 0750 /opt/app/deploy.sh

%{ if initial_image != "" ~}
/opt/app/deploy.sh '${initial_image}' || echo "initial deploy failed; CI will deploy the first release"
%{ endif ~}
