# Deploy to AWS (ECR + ECS Fargate + GitHub OIDC)

Order matters: run the setup BEFORE pushing, otherwise the first CD run fails.

1. Install AWS CLI v2. Sign in with an IAM Identity Center or admin user (not root): `aws configure sso` or `aws configure`.
2. Set a budget alert in AWS Billing.
3. Copy these files into the repo and delete `.github/workflows/deploy.yml`.
4. Start Docker Desktop, then in Git Bash, from the repo root: `bash aws/setup.sh`
5. Add the two printed values as GitHub repository variables.
6. `bash aws/url.sh` and open the address (running the initial image).
7. Commit and push to `master` (include the generated `aws/task-definition.json`). Watch the CD run.
8. `bash aws/url.sh` again (the IP changes on each deployment).
9. When done testing: `bash aws/teardown.sh`, and disable the CD workflow or it will fail on the next push.

Region: `eu-central-1` by default. To change it: `export AWS_REGION=...` before every script.
The DOCKER_USERNAME / DOCKER_PASSWORD secrets are no longer used and can be deleted.

## Section 8 (api + worker)
- One ECR repository, task definition and service per component: `client`, `api`, `worker`.
- The deploy job becomes a matrix over the three.
- An Application Load Balancer routes `/api/*` to `api`, the rest to `client`. `worker` has no load balancer.
- Postgres -> RDS, Redis -> ElastiCache; their security groups allow traffic only from the services' security groups.
  Passwords go in Secrets Manager and are referenced from the task definition.
- For short experiments, Postgres and Redis can run as containers, but their data is lost when the task is replaced.
