#!/usr/bin/env bash
# Run from the repo root in Git Bash: bash aws/setup.sh
set -euo pipefail
source aws/config.sh

ACCOUNT=$(q aws sts get-caller-identity --query Account --output text)
REGISTRY="$ACCOUNT.dkr.ecr.$AWS_REGION.amazonaws.com"
IMAGE="$REGISTRY/$APP:initial"
echo "Account $ACCOUNT, region $AWS_REGION"

echo "== 1. ECR repository"
aws ecr describe-repositories --repository-names $APP >/dev/null 2>&1 ||
  aws ecr create-repository --repository-name $APP --image-tag-mutability IMMUTABLE \
    --image-scanning-configuration scanOnPush=true >/dev/null
aws ecr put-lifecycle-policy --repository-name $APP --lifecycle-policy-text \
  '{"rules":[{"rulePriority":1,"description":"keep last 10","selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":10},"action":{"type":"expire"}}]}' >/dev/null

echo "== 2. First image (Docker Desktop must be running)"
if ! aws ecr describe-images --repository-name $APP --image-ids imageTag=initial >/dev/null 2>&1; then
  docker build --platform linux/amd64 -t "$IMAGE" .
  # Windows Credential Manager rejects the long ECR token, so skip "docker login"
  # and keep it in a temporary config folder that is deleted on exit.
  trap 'rm -rf .ecr-auth' EXIT
  mkdir -p .ecr-auth
  AUTH=$(printf 'AWS:%s' "$(q aws ecr get-login-password)" | base64 -w0)
  printf '{"auths":{"%s":{"auth":"%s"}}}' "$REGISTRY" "$AUTH" > .ecr-auth/config.json
  docker --config .ecr-auth push "$IMAGE"
  rm -rf .ecr-auth
fi

echo "== 3. Task execution role and logs"
aws iam get-role --role-name $EXEC_ROLE >/dev/null 2>&1 ||
  aws iam create-role --role-name $EXEC_ROLE --assume-role-policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ecs-tasks.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
aws iam attach-role-policy --role-name $EXEC_ROLE \
  --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
aws logs create-log-group --log-group-name $LOG_GROUP 2>/dev/null || true
aws logs put-retention-policy --log-group-name $LOG_GROUP --retention-in-days 7

echo "== 4. Task definition"
cat > aws/task-definition.json <<JSON
{
  "family": "frontend",
  "networkMode": "awsvpc",
  "requiresCompatibilities": ["FARGATE"],
  "cpu": "256",
  "memory": "512",
  "executionRoleArn": "arn:aws:iam::$ACCOUNT:role/$EXEC_ROLE",
  "containerDefinitions": [
    {
      "name": "frontend",
      "image": "$IMAGE",
      "essential": true,
      "portMappings": [{ "containerPort": 80, "protocol": "tcp" }],
      "healthCheck": {
        "command": ["CMD-SHELL", "wget -q -O /dev/null http://127.0.0.1/ || exit 1"],
        "interval": 30, "timeout": 5, "retries": 3, "startPeriod": 10
      },
      "logConfiguration": {
        "logDriver": "awslogs",
        "options": {
          "awslogs-group": "$LOG_GROUP",
          "awslogs-region": "$AWS_REGION",
          "awslogs-stream-prefix": "ecs"
        }
      }
    }
  ]
}
JSON
sleep 10   # let IAM propagate
aws ecs register-task-definition --cli-input-json file://aws/task-definition.json >/dev/null

echo "== 5. Cluster and security group"
aws iam create-service-linked-role --aws-service-name ecs.amazonaws.com >/dev/null 2>&1 || true
aws ecs create-cluster --cluster-name $CLUSTER >/dev/null
VPC=$(q aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)
[ "$VPC" != "None" ] || { echo "No default VPC in $AWS_REGION. Run: aws ec2 create-default-vpc"; exit 1; }
SUBNETS=$(q aws ec2 describe-subnets --filters Name=vpc-id,Values=$VPC Name=default-for-az,Values=true \
  --query 'Subnets[].SubnetId' --output text | tr '\t' ',')
SG=$(q aws ec2 describe-security-groups --filters Name=vpc-id,Values=$VPC Name=group-name,Values=$SG_NAME \
  --query 'SecurityGroups[0].GroupId' --output text)
if [ "$SG" = "None" ]; then
  SG=$(q aws ec2 create-security-group --group-name $SG_NAME --description "HTTP to frontend" \
    --vpc-id $VPC --query GroupId --output text)
  aws ec2 authorize-security-group-ingress --group-id $SG --protocol tcp --port 80 --cidr 0.0.0.0/0 >/dev/null
fi

echo "== 6. Service"
STATUS=$(q aws ecs describe-services --cluster $CLUSTER --services $SERVICE --query 'services[0].status' --output text)
if [ "$STATUS" != "ACTIVE" ]; then
  aws ecs create-service --cluster $CLUSTER --service-name $SERVICE --task-definition frontend \
    --desired-count 1 --launch-type FARGATE \
    --deployment-configuration 'deploymentCircuitBreaker={enable=true,rollback=true}' \
    --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SG],assignPublicIp=ENABLED}" >/dev/null
fi

echo "== 7. GitHub OIDC and deploy role"
OIDC_ARN="arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com"
aws iam get-open-id-connect-provider --open-id-connect-provider-arn $OIDC_ARN >/dev/null 2>&1 ||
  aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com \
    --client-id-list sts.amazonaws.com >/dev/null

# Repos created (or renamed) after 2026-07-15 put numeric IDs in the token "sub". Trust both exact forms.
INFO=$(curl -fsS https://api.github.com/repos/$GITHUB_OWNER/$GITHUB_REPO)
REPO_ID=$(echo "$INFO" | grep -m1 -oE '"id": *[0-9]+' | grep -oE '[0-9]+')
OWNER_ID=$(echo "$INFO" | grep -A3 -m1 '"owner"' | grep -m1 -oE '"id": *[0-9]+' | grep -oE '[0-9]+')
[ -n "$REPO_ID" ] && [ -n "$OWNER_ID" ] || { echo "Could not read GitHub IDs"; exit 1; }

cat > aws/trust-policy.json <<JSON
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "$OIDC_ARN" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
        "token.actions.githubusercontent.com:sub": [
          "repo:$GITHUB_OWNER/$GITHUB_REPO:ref:refs/heads/$BRANCH",
          "repo:$GITHUB_OWNER@$OWNER_ID/$GITHUB_REPO@$REPO_ID:ref:refs/heads/$BRANCH"
        ]
      }
    }
  }]
}
JSON

cat > aws/deploy-policy.json <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
    { "Effect": "Allow",
      "Action": ["ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
                 "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage",
                 "ecr:GetDownloadUrlForLayer", "ecr:DescribeImages"],
      "Resource": "arn:aws:ecr:$AWS_REGION:$ACCOUNT:repository/$APP" },
    { "Effect": "Allow", "Action": ["ecs:RegisterTaskDefinition", "ecs:DescribeTaskDefinition"], "Resource": "*" },
    { "Effect": "Allow", "Action": ["ecs:DescribeServices", "ecs:UpdateService"],
      "Resource": "arn:aws:ecs:$AWS_REGION:$ACCOUNT:service/$CLUSTER/$SERVICE" },
    { "Effect": "Allow", "Action": "iam:PassRole",
      "Resource": "arn:aws:iam::$ACCOUNT:role/$EXEC_ROLE",
      "Condition": { "StringEquals": { "iam:PassedToService": "ecs-tasks.amazonaws.com" } } }
  ]
}
JSON

aws iam get-role --role-name $DEPLOY_ROLE >/dev/null 2>&1 ||
  aws iam create-role --role-name $DEPLOY_ROLE --assume-role-policy-document file://aws/trust-policy.json >/dev/null
aws iam update-assume-role-policy --role-name $DEPLOY_ROLE --policy-document file://aws/trust-policy.json
aws iam put-role-policy --role-name $DEPLOY_ROLE --policy-name deploy --policy-document file://aws/deploy-policy.json

echo
echo "Done. Add these GitHub repository variables (Settings > Secrets and variables > Actions > Variables):"
echo "  AWS_REGION   = $AWS_REGION"
echo "  AWS_ROLE_ARN = arn:aws:iam::$ACCOUNT:role/$DEPLOY_ROLE"
