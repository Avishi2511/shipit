# ShipIt

A small FastAPI service deployed to AWS EC2 through a fully automated CI/CD pipeline. The app is deliberately simple. The project demonstrates the delivery path: containerization, infrastructure as code, keyless cloud authentication, automated deployment, health verification and rollback.

- **No long-lived credentials**: GitHub Actions authenticates to AWS with OIDC.
- **No SSH**: deploys run through AWS Systems Manager (SSM) Run Command. Port 22 is never opened.
- **Least privilege**: IAM is scoped to this repo, this branch, this ECR repository and this instance.
- **Verified deploys**: a new image is health-checked before it replaces the running one.

See [PRD.md](PRD.md) for requirements and [plan.md](plan.md) for the implementation plan.

## Architecture

```mermaid
flowchart LR
    Dev[Developer] -->|git push main| GH[GitHub Repository]
    GH --> GHA[GitHub Actions]
    GHA -->|OIDC token| STS[AWS STS / IAM OIDC provider]
    STS -->|temporary credentials| GHA
    GHA -->|docker push :sha| ECR[(Amazon ECR)]
    GHA -->|SSM SendCommand| SSM[AWS Systems Manager]
    SSM --> EC2
    subgraph AWS Project / Region
        ECR
        SSM
        EC2[EC2 · Amazon Linux 2023<br/>Docker + SSM Agent]
    end
    EC2 -->|docker pull| ECR
    User[Internet user] -->|HTTP :80| EC2
```

## Endpoints

| Route | Response |
|---|---|
| `GET /` | App name and welcome message |
| `GET /health` | `{"status": "healthy"}` |
| `GET /version` | The deployed Git commit SHA (`"unknown"` if `GIT_SHA` is unset) |

Unknown routes return a JSON 404. Unhandled errors return a JSON 500 with no stack trace. Logs are JSON, one line per request.

## Run and test locally

```bash
python -m venv .venv && source .venv/bin/activate   # Windows: .venv\Scripts\activate
pip install -r requirements-dev.txt
pytest

docker build -t shipit:local .
docker run -d -p 8000:8000 -e GIT_SHA=local shipit:local
curl localhost:8000/version
```

## Deploy to AWS

Prerequisites: Terraform, an AWS project with credentials for the selected Region (`ap-southeast-2`), and this repository on GitHub.

1. **Create the infrastructure** (ECR, EC2, IAM, OIDC):
   ```bash
   cd terraform
   terraform init
   terraform plan
   terraform apply
   ```
2. **Wait for the instance to register with SSM** (a minute or two after the apply).
3. **Set the GitHub repository variables** (Settings > Secrets and variables > Actions > Variables) from the Terraform outputs. These are not secrets.

   | Variable | Terraform output |
   |---|---|
   | `AWS_ROLE_ARN` | `github_actions_role_arn` |
   | `AWS_REGION` | `aws_region` |
   | `INSTANCE_ID` | `instance_id` |
   | `ECR_REPOSITORY` | `ecr_repository_name` |

4. **Push to `main`.** The workflow tests, builds, pushes the image tagged with the commit SHA, then deploys it.
5. Check it: `curl http://<instance_public_ip>/version` returns the commit SHA.

The infrastructure must exist before the first push, or the workflow fails.

## How a deploy works

`scripts/deploy.sh` is installed on the instance (through user data) and run by SSM:

1. Log in to ECR with the instance role and pull the image.
2. Start the new container on a temporary port (8001) and poll `/health`.
3. If it never becomes healthy, remove it and **exit 1**. The running container is untouched and the workflow fails.
4. If healthy, stop the old container and start the new one on port 80.
5. Record `current` and `previous` in `/opt/shipit/state`, only after success.

Re-running the same image is a no-op. If the new container fails on port 80, the script restarts the previous image and exits non-zero.

## Roll back

Redeploy the previous image through SSM:

```bash
aws ssm send-command \
  --document-name AWS-RunShellScript \
  --instance-ids <instance_id> \
  --parameters 'commands=["/opt/shipit/deploy.sh rollback"]'
```

## Tear down

```bash
cd terraform
terraform destroy
```

The ECR repository is created with `force_delete`, so it is removed even though it holds images. Afterwards, confirm no EC2 instances, ECR repositories, IAM roles or OIDC providers named `shipit` remain, and remove the GitHub repository variables. Running 24/7 costs roughly $15/month, so destroy the stack when you are done. An AWS Budget alert is recommended.

## Security design

- GitHub's OIDC token is trusted only for this repository's `main` branch with audience `sts.amazonaws.com`. The subject uses GitHub's immutable format with numeric IDs (`repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main`), so the trust survives a rename or transfer. Find the IDs with `gh api users/<owner> --jq .id` and `gh api repos/<owner>/<repo> --jq .id`, and set them in `github_owner_id` and `github_repo_id`.
- The GitHub role can push to this ECR repository and run `ssm:SendCommand` against this instance and the `AWS-RunShellScript` document only.
- The instance role has `AmazonSSMManagedInstanceCore` plus pull access to this ECR repository.
- Wildcard resources exist only where the API does not support resource-level permissions: `ecr:GetAuthorizationToken` and `ssm:GetCommandInvocation`.
- The security group allows inbound TCP 80 only. The instance has no key pair, requires IMDSv2 and has an encrypted root volume.
- The container runs as a non-root user.

## Known limitations

- Plain HTTP on a public IP, with no HTTPS or custom domain.
- A single instance. Each successful deploy has a gap of roughly 1-3 seconds while the container swaps onto port 80.
- Terraform state is local and must never be committed.
- Changing `scripts/deploy.sh` changes the instance's user data, which replaces the instance.

## Future work

Application Load Balancer with HTTPS, an S3 Terraform backend with locking, image and IaC scanning in CI, CloudWatch monitoring, blue/green deployment and pull-request `terraform plan` comments.
