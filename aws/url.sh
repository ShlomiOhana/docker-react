#!/usr/bin/env bash
# Prints the current public address (it changes on every deployment)
set -euo pipefail
source aws/config.sh
aws ecs wait services-stable --cluster $CLUSTER --services $SERVICE
TASK=$(q aws ecs list-tasks --cluster $CLUSTER --service-name $SERVICE --query 'taskArns[0]' --output text)
ENI=$(q aws ecs describe-tasks --cluster $CLUSTER --tasks $TASK \
  --query "tasks[0].attachments[0].details[?name=='networkInterfaceId'].value" --output text)
echo "http://$(q aws ec2 describe-network-interfaces --network-interface-ids $ENI \
  --query 'NetworkInterfaces[0].Association.PublicIp' --output text)"
