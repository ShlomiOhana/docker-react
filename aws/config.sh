export MSYS_NO_PATHCONV=1   # stop Git Bash from rewriting /ecs/... into a Windows path
export AWS_PAGER=""
export AWS_REGION="${AWS_REGION:-eu-central-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
GITHUB_OWNER=ShlomiOhana
GITHUB_REPO=docker-react
BRANCH=master
APP=docker-react
CLUSTER=docker-course
SERVICE=frontend
LOG_GROUP=/ecs/frontend
EXEC_ROLE=ecsTaskExecutionRole
DEPLOY_ROLE=github-docker-react-deploy
SG_NAME=frontend-web
q() { "$@" | tr -d '\r'; }   # aws.exe on Windows adds CR to output
