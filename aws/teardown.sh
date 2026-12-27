#!/usr/bin/env bash
# Deletes what costs money. IAM roles and the OIDC provider are free and stay.
set -uo pipefail
source aws/config.sh
aws ecs delete-service --cluster $CLUSTER --service $SERVICE --force >/dev/null
aws ecs wait services-inactive --cluster $CLUSTER --services $SERVICE
aws ecs delete-cluster --cluster $CLUSTER >/dev/null
aws ecr delete-repository --repository-name $APP --force >/dev/null
aws logs delete-log-group --log-group-name $LOG_GROUP
echo "Removed service, cluster, ECR repository and logs."
