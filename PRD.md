# ShipIt: Product Requirements Document

| | |
|---|---|
| **Status** | Draft v1.0 |
| **Type** | Portfolio / learning project (DevOps & Platform Engineering) |
| **Target** | Working MVP, deployable and destroyable on demand |

---

## 1. Overview

**ShipIt** is a small FastAPI service deployed to AWS EC2 through a fully automated CI/CD pipeline. The application is deliberately simple. The project exists to demonstrate end-to-end delivery skills: containerization, infrastructure as code, keyless cloud authentication, automated deployment, health verification and rollback.

### 1.1 Problem statement

Beginner and junior DevOps portfolios often show isolated pieces (a Dockerfile, a Terraform file) but not a complete, secure delivery pipeline. ShipIt shows the full path from `git push` to a verified live deployment, using current best practices: no long-lived credentials, no SSH, least-privilege IAM and reproducible infrastructure.

### 1.2 Goals

1. A push to `main` automatically tests, builds, publishes and deploys the application with no manual steps.
2. All infrastructure is defined in Terraform and can be created or destroyed with a single command.
3. No secrets or long-lived AWS credentials exist anywhere in the repo or in GitHub.
4. Deployments are verified by a health check, and failed deployments are rolled back or reported as failures.
5. The repository is clean and documented enough to present on a resume, in screenshots and in a demo video.
6. Total AWS spend stays within roughly $5 for the build, test and record phase.

### 1.3 Non-goals

- Kubernetes, ECS, EKS, Jenkins, GCP or Azure.
- Multi-region, multi-account or high-availability setups.
- Load balancers, auto scaling, custom domains, HTTPS and WAF (listed as future work).
- A database or any persistent application state.
- Running the platform continuously after the demo is recorded.

### 1.4 Target users

| User | Need |
|---|---|
| **Project owner** (the learner) | Build, understand and demo a complete pipeline without hand-implementing every part |
| **Recruiters / interviewers** | Quickly see the architecture, code quality and a working demo |
| **Future maintainers** | Clone, configure and deploy by following the README |

---

## 2. Scope

### 2.1 In scope (MVP)

- FastAPI application with three endpoints, structured logging and unit tests.
- Dockerized, non-root, health-checked container.
- Terraform for ECR, EC2, security group, IAM roles and instance profile, and GitHub OIDC.
- GitHub Actions workflow with two jobs: test and build, then deploy.
- Deployment through AWS Systems Manager (SSM) Run Command, with no SSH.
- Idempotent on-instance deploy script with previous-tag tracking and rollback.
- Complete README with an architecture diagram.

### 2.2 Out of scope (future work)

- Application Load Balancer, HTTPS (ACM) and a custom domain (Route 53).
- Blue/green deployment with two instances.
- Monitoring and alerting (CloudWatch alarms, dashboards).
- Terraform remote state (S3 backend with locking).
- Vulnerability scanning of images (ECR scan, Trivy) and `tfsec` checks in CI.

---

## 3. Architecture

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

### 3.1 Components

| Component | Purpose |
|---|---|
| **FastAPI app** | `/`, `/health`, `/version` endpoints |
| **Docker image** | Lightweight Python image, non-root user, port 8000, `HEALTHCHECK` |
| **ECR repository** | Stores images tagged with the Git commit SHA, with a lifecycle policy keeping the last 5 |
| **EC2 instance** | Amazon Linux 2023, runs Docker, managed through SSM |
| **Security group** | Inbound HTTP (80) only, with no port 22 |
| **EC2 instance role** | `AmazonSSMManagedInstanceCore` plus a minimal ECR pull policy |
| **GitHub OIDC provider and role** | Lets the workflow assume a role with short-lived credentials, restricted to this repo and branch |
| **SSM Run Command** | Remote execution of the deploy script, with no SSH |

### 3.2 Request and deployment flow

1. Developer pushes to `main`.
2. **Job 1** runs pytest, authenticates with AWS via OIDC, builds the image, tags it with `${GITHUB_SHA}` and pushes it to ECR.
3. **Job 2** (runs only if Job 1 succeeds) sends an SSM command to the instance, passing the image URI and SHA.
4. The instance deploy script logs in to ECR, pulls the image, starts the new container, checks `/health` and records the result.
5. If the health check fails, the script restores the previous image, and the workflow fails.

---

## 4. Functional requirements

### 4.1 Application

| ID | Requirement |
|---|---|
| APP-1 | `GET /` returns `200` with JSON containing the app name and a welcome message. |
| APP-2 | `GET /health` returns `200` with JSON `{"status": "healthy"}`. |
| APP-3 | `GET /version` returns `200` with the deployed Git commit SHA, read from the `GIT_SHA` environment variable. It returns `"unknown"` if unset. |
| APP-4 | Unknown routes return `404` JSON. Unhandled exceptions return `500` JSON with no stack trace leaked to the client. |
| APP-5 | Logs are structured (JSON) and include timestamp, level, method, path, status code and duration. |
| APP-6 | Pytest unit tests cover all endpoints, the error paths and the `GIT_SHA` behaviour. |

### 4.2 Container

| ID | Requirement |
|---|---|
| DOC-1 | Base image is a slim Python image, with a pinned version. |
| DOC-2 | The process runs as a non-root user. |
| DOC-3 | Port 8000 is exposed. |
| DOC-4 | A `HEALTHCHECK` calls `/health`. |
| DOC-5 | Uvicorn runs without `--reload`, with a production-appropriate host and worker setting. |
| DOC-6 | `.dockerignore` excludes tests, the `.git` folder, virtual environments, `.terraform`, state files and env files. |
| DOC-7 | The commit SHA is passed to the container as the `GIT_SHA` environment variable at start. |

### 4.3 Infrastructure (Terraform)

| ID | Requirement |
|---|---|
| INF-1 | Provision an ECR repository with scan on push and a lifecycle policy of 5 images. |
| INF-2 | Provision an EC2 instance on the latest Amazon Linux 2023 AMI, resolved through an SSM public parameter and not hardcoded. |
| INF-3 | Provision a security group allowing inbound TCP 80 only. Port 22 is never opened. |
| INF-4 | Provision an EC2 role and instance profile with `AmazonSSMManagedInstanceCore` and a scoped ECR pull policy for this repository only. |
| INF-5 | Provision a GitHub OIDC provider (or reference an existing one) and a GitHub Actions role. |
| INF-6 | The trust policy restricts the role to `repo:<owner>/<repo>:ref:refs/heads/main` and the audience `sts.amazonaws.com`. |
| INF-7 | The GitHub role may push to this ECR repository only, and may run SSM `SendCommand` against this instance and this document only, plus read command results. |
| INF-8 | EC2 user data installs and enables Docker, ensures the SSM Agent is running, creates the deployment directory, installs the deploy script and verifies ECR login capability. |
| INF-9 | IMDSv2 is required on the instance and the root volume is encrypted. |
| INF-10 | Outputs: EC2 public IP, ECR repository URL and GitHub Actions role ARN. |
| INF-11 | All resources use consistent tags and variables, with no hardcoded account IDs. |

### 4.4 CI/CD (GitHub Actions)

| ID | Requirement |
|---|---|
| CI-1 | The workflow triggers on pushes to `main`. |
| CI-2 | Job 1 (test and build): checkout, set up Python, install dependencies, run pytest, configure AWS through OIDC, log in to ECR, build, tag with the commit SHA and push. |
| CI-3 | Job 2 (deploy) depends on Job 1 and invokes SSM `SendCommand` with the image URI and SHA. |
| CI-4 | The workflow waits for the SSM command to finish and fails if the command status is not `Success`. |
| CI-5 | Workflow permissions are minimal (`id-token: write`, `contents: read`). |
| CI-6 | No AWS keys are stored in GitHub secrets. Only non-secret configuration, such as the role ARN, region and instance ID, is stored as repository variables. |

### 4.5 Deployment script (on EC2)

| ID | Requirement |
|---|---|
| DEP-1 | Accepts an image tag or image URI as an argument. |
| DEP-2 | Authenticates to ECR using the instance role. |
| DEP-3 | Pulls the specified image. |
| DEP-4 | Starts the new container on a temporary port or name, and checks that its `/health` endpoint responds before switching traffic. The aim is minimal downtime. |
| DEP-5 | Records the currently running tag as `previous` and the new tag as `current` in a state file. The `previous` tag is updated only after a successful health check. |
| DEP-6 | Is idempotent. Re-running with the same tag leaves the system in the same healthy state. |
| DEP-7 | Provides a `rollback` command that redeploys the `previous` tag. |
| DEP-8 | Exits non-zero on any failure, so the pipeline fails. |

---

## 5. Non-functional requirements

### 5.1 Security

- No hardcoded credentials, no committed secrets and no SSH.
- OIDC trust is scoped to one repository and one branch.
- Least-privilege IAM, with resource-level ARNs and no `*` actions or resources, except where a service requires it (for example `ecr:GetAuthorizationToken`).
- Container runs as non-root, IMDSv2 is enforced and the EBS volume is encrypted.
- `.gitignore` covers `*.tfstate*`, `.terraform/`, `*.tfvars` and `.env`.

> **Note:** the account is under AWS's managed IAM experience with managed SCPs and RCPs. IAM policies required for services to work with each other are still created in this project. Permissions for human access are managed by AWS.

### 5.2 Reliability

- A failed deployment never leaves the application without a running healthy container.
- The previous working image is preserved for rollback.

### 5.3 Cost

| Item | Estimate |
|---|---|
| Running 24/7 (`t3.micro`, 20 GB gp3, public IPv4, ECR) | ~$15/month |
| Build, test and record phase (about 1 week) | ~$2–5 |
| After `terraform destroy` | ~$0 |

Cost controls: small instance, ECR lifecycle policy, small encrypted volume, a documented destroy procedure and an AWS Budget alert (recommended).

### 5.4 Maintainability and documentation

- Terraform is split into readable files (`main.tf`, `iam.tf`, `ecr.tf`, `variables.tf`, `outputs.tf` and so on), formatted with `terraform fmt` and valid under `terraform validate`.
- The README documents setup, deployment, testing, rollback and teardown.

---

## 6. Constraints and assumptions

| # | Item |
|---|---|
| 1 | The project runs in a **single AWS Region**, determined by the account's contact address. The local config shows `ap-southeast-2`, which must be confirmed in AWS Settings > View all projects > Overview > Additional Info > Region. All Regional resources must be created in that Region. |
| 2 | The account is on the **Free plan with credits**, so only supported services and instance types are available. EC2, ECR, IAM and SSM must be verified as available, along with the instance type. |
| 3 | Lambda@Edge, CloudFormation StackSets, cross-Region replication and multi-Region features are **not used**. |
| 4 | Terraform state is **local** for the MVP. This is acceptable for a single-user demo, but the state file must never be committed. |
| 5 | The instance has a public IP and serves plain HTTP. No HTTPS is configured in the MVP. |
| 6 | Tools needed locally: Git, Python 3.x, Docker, Terraform and AWS CLI. These must be verified before building. |
| 7 | A GitHub account and repository are required for OIDC and Actions. |

---

## 7. Deliverables

```
shipit/
├── app/
│   ├── main.py
│   └── logging_config.py
├── tests/
│   └── test_main.py
├── scripts/
│   └── deploy.sh            # installed on EC2
├── terraform/
│   ├── main.tf
│   ├── ecr.tf
│   ├── ec2.tf
│   ├── iam.tf
│   ├── oidc.tf
│   ├── variables.tf
│   ├── outputs.tf
│   └── user_data.sh.tftpl
├── .github/workflows/deploy.yml
├── Dockerfile
├── .dockerignore
├── .gitignore
├── requirements.txt
├── PRD.md
└── README.md
```

---

## 8. Delivery plan

| Phase | Work | Exit criteria |
|---|---|---|
| **0. Prerequisites** | Check Git, Python, Docker, Terraform, AWS CLI; confirm Region and instance-type eligibility | All tools present, Region confirmed |
| **1. Application** | FastAPI app, logging, pytest | Tests pass locally |
| **2. Container** | Dockerfile, `.dockerignore` | Image builds, runs as non-root and passes its health check |
| **3. Infrastructure** | Terraform files | `terraform fmt` and `terraform validate` pass, and the plan is reviewed |
| **4. Pipeline** | Workflow YAML and deploy script | YAML validates, with IAM and secret checks done |
| **5. Apply (needs approval)** | `terraform apply` | Resources created, outputs captured |
| **6. First deploy** | Configure GitHub variables, push to `main` | Workflow is green and `/health` responds on the public IP |
| **7. Verify and record** | Test endpoints, test rollback, capture screenshots and video | All acceptance criteria met |
| **8. Teardown (needs approval)** | `terraform destroy` | No billable resources remain |

> Nothing is created in AWS without **explicit approval** at phases 5 and 8.

---

## 9. Acceptance criteria

1. `pytest` passes locally and in CI.
2. `docker build` succeeds, and the container runs as a non-root user and reports healthy.
3. `terraform fmt -check` and `terraform validate` pass.
4. A push to `main` produces a successful, fully automated run that ends with the new version live.
5. `GET http://<public-ip>/version` returns the commit SHA of the latest push.
6. A deliberately broken deployment fails the workflow, and the previous version continues to serve traffic.
7. The rollback command restores the previous tag.
8. Port 22 is closed, and no SSH key pair is attached to the instance.
9. A scan of the repo finds no secrets, no AWS keys and no state files.
10. IAM review finds no wildcard resources or actions beyond the documented exceptions.
11. `terraform destroy` removes everything, and a follow-up listing of EC2, ECR and IAM resources shows none left.

---

## 10. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Free plan does not support the chosen instance type or service | Blocks deployment | Verify eligibility before `terraform apply` |
| Wrong Region | Resource creation is denied | Confirm Region in AWS Settings first |
| Forgetting to destroy the stack | About $15/month | README teardown steps, Budget alert and a reminder from the assistant at the end |
| SSM Agent not registered | Deploys fail | Instance role has SSM policy, user data checks the agent and the pipeline reports status clearly |
| OIDC trust misconfigured | Pipeline cannot authenticate | Test the trust condition, with the repo name as a variable |
| Plain HTTP, public instance | Not production-grade | Documented as a known limitation, with HTTPS in future work |
| Terraform state committed by mistake | Secret and infra leak | `.gitignore` and a pre-publish secret scan |
| Spend limit pauses the project | Sudden "Access Denied" | Check AWS Settings > Billing first if previously working operations fail |

---

## 11. Open questions

1. What is the project's assigned Region (confirm `ap-southeast-2`)?
2. Is `t3.micro` eligible on the Free plan?
3. Will the GitHub repository be public or private? The answer affects Actions minutes and who can see the code.
4. What are the GitHub owner and repository names? They are needed for the OIDC trust policy.
5. Does a GitHub OIDC provider already exist in the AWS account? Only one can exist per URL, so Terraform must create it or look it up.

---

## 12. Future enhancements

- Application Load Balancer, ACM certificate and Route 53 domain for HTTPS.
- S3 backend with state locking for Terraform.
- Image vulnerability scanning and `tfsec` or Checkov in CI.
- CloudWatch agent, logs, alarms and a dashboard.
- Blue/green deployment across two instances.
- Pull-request workflow with `terraform plan` comments.
