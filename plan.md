# ShipIt: Implementation Plan

Companion to `PRD.md` (Draft v1.0). This file says **how** we will build the MVP. Nothing here has been implemented yet.

## 0. Decisions locked in

| # | Decision | Value |
|---|---|---|
| 1 | Guidance level | Medium (saved in `CLAUDE.md`) |
| 2 | GitHub repo | `Avishi2511/shipit`, **public** |
| 3 | AWS Region | `ap-southeast-2` (from `~/.aws/config`; still to be confirmed in AWS Settings > View all projects > Overview > Additional Info > Region) |
| 4 | OIDC provider | Terraform **creates** it (check IAM first for an existing one) |
| 5 | Deploy strategy | **Option B**: health-check the new container on a temporary port (8001), then swap onto port 80. Expect about 1-3 s of downtime per successful deploy. A failed health check never touches the running container. |
| 6 | Terraform state | Local, never committed |
| 7 | Image tag | Full 40-character Git commit SHA (`${GITHUB_SHA}`) |

### Proposed small deviations from the PRD (flag if you disagree)

- Add `requirements-dev.txt` (pytest, httpx) so the Docker image carries only runtime dependencies. `requirements.txt` stays runtime-only.
- Add a `concurrency` group in the workflow so two pushes cannot deploy at the same time.
- Set `force_delete = true` on the ECR repository so `terraform destroy` works while images exist (needed for acceptance criterion 11).

---

## 1. Phase 0: Prerequisites (read-only, no AWS changes)

| Step | Action | Exit check |
|---|---|---|
| 0.1 | Verify local tools: `git`, `python --version`, `docker --version`, `terraform -version`, `aws --version` | All present. Install anything missing, with approval. |
| 0.2 | Confirm identity and Region: `aws sts get-caller-identity` and `aws configure get region` | Region is `ap-southeast-2`. User confirms it in AWS Settings. |
| 0.3 | Check plan and service availability: `aws freetier get-account-plan-state`, then the supported-services list | EC2, ECR, IAM and SSM are available. `t3.micro` is eligible, or we pick the nearest eligible type. |
| 0.4 | Confirm a **default VPC** with a public subnet exists in the Region (`describe-vpcs`, `describe-subnets`) | Found. If not, add a small VPC to the Terraform scope and tell the user. |
| 0.5 | Check whether a GitHub OIDC provider already exists (`iam list-open-id-connect-providers`) | If one exists, switch `oidc.tf` to a data source. |
| 0.6 | Create the GitHub repo `Avishi2511/shipit`, set the remote, and make the initial commit | `git remote -v` shows the remote. |
| 0.7 | Recommend an AWS Budget alert (about $5) in the Billing and Cost Management console | The user confirms or declines. |

---

## 2. Phase 1: Application

Files: `app/__init__.py`, `app/main.py`, `app/logging_config.py`, `tests/test_main.py`, `requirements.txt`, `requirements-dev.txt`

**`app/main.py`** (FastAPI)

- `GET /` returns `{"app": "ShipIt", "message": "Welcome to ShipIt"}`. (APP-1)
- `GET /health` returns `{"status": "healthy"}`. (APP-2)
- `GET /version` returns `{"version": os.getenv("GIT_SHA", "unknown")}`. The env var is read per request, so tests can patch it. (APP-3)
- Exception handlers: 404 returns `{"detail": "Not found"}` as JSON. A catch-all `Exception` handler returns 500 `{"detail": "Internal server error"}` with no traceback in the response, and logs the traceback server-side. (APP-4)
- HTTP middleware logs one JSON line per request with `timestamp`, `level`, `method`, `path`, `status_code` and `duration_ms`. (APP-5)

**`app/logging_config.py`**: a stdlib `logging` JSON formatter, with no extra dependencies. It also quiets uvicorn's default access log so there are no duplicate lines.

**`tests/test_main.py`** (APP-6)

- All three endpoints: status code and body.
- `/version` with `GIT_SHA` set (via `monkeypatch`) and unset (`"unknown"`).
- Unknown route returns 404 JSON.
- Forced exception returns 500 JSON with no stack trace in the body. This uses a test-only route and `TestClient(raise_server_exceptions=False)`.
- A log line is emitted with the expected fields (via `caplog`).

**Dependencies**: `fastapi`, `uvicorn[standard]` in `requirements.txt`, and `pytest`, `httpx` in `requirements-dev.txt`, all with pinned versions.

**Exit**: `pytest` passes locally in a fresh venv.

---

## 3. Phase 2: Container

Files: `Dockerfile`, `.dockerignore`

**Dockerfile**

- `FROM python:3.12-slim` (pinned minor version). (DOC-1)
- Create a non-root user (for example `app`, UID 10001) and `USER app`. (DOC-2)
- Copy `requirements.txt`, then `pip install --no-cache-dir -r`, then copy `app/` (good layer caching).
- `EXPOSE 8000`. (DOC-3)
- `HEALTHCHECK` using Python's `urllib` against `http://127.0.0.1:8000/health`, because the slim image has no `curl`. (DOC-4)
- `CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]`. There is no `--reload`, and one worker suits a 1 GB `t3.micro`. (DOC-5)
- `GIT_SHA` is **not** baked in. It is injected at run time with `-e GIT_SHA=...`. (DOC-7)

**`.dockerignore`**: `.git`, `tests/`, `.venv`/`venv`, `__pycache__`, `.terraform`, `*.tfstate*`, `*.tfvars`, `.env*`, `terraform/`, `*.md`, `.github/`. (DOC-6)

**Verification (local)**

1. `docker build -t shipit:local .`
2. `docker run -d -p 8000:8000 -e GIT_SHA=abc123 shipit:local`
3. `curl localhost:8000/health` and `/version` (should return `abc123`).
4. `docker exec <c> id` shows a non-root UID.
5. `docker ps` shows `healthy` after the start period.

---

## 4. Phase 3: Infrastructure (Terraform, files written and validated only)

Directory `terraform/`. Provider `aws ~> 5.x` (or the latest 6.x if compatible), Terraform `>= 1.5`. Local state. A `default_tags` block applies consistent tags to every resource (`Project=shipit`, `ManagedBy=terraform`).

### `variables.tf`

| Variable | Default | Notes |
|---|---|---|
| `aws_region` | `ap-southeast-2` | |
| `project_name` | `shipit` | Used for naming and tags |
| `github_owner` | `Avishi2511` | |
| `github_repo` | `shipit` | |
| `github_branch` | `main` | |
| `instance_type` | `t3.micro` | Revisit after 0.3 |
| `root_volume_size` | `20` | GB, gp3 |

No account IDs are hardcoded. They come from `data.aws_caller_identity`.

### `main.tf`

Provider, `required_providers`, `default_tags`, and data sources: `aws_caller_identity`, the default VPC, its subnets, and `aws_ssm_parameter` for the AL2023 AMI (`/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64`). (INF-2, INF-11)

### `ecr.tf` (INF-1)

- `aws_ecr_repository`: `image_scanning_configuration.scan_on_push = true`, `force_delete = true`, encrypted (AES256).
- `aws_ecr_lifecycle_policy`: keep the last 5 images.

### `ec2.tf` (INF-2, 3, 8, 9)

- `aws_security_group`: ingress TCP 80 from `0.0.0.0/0` **only**, no port 22, egress all (needed for the ECR, SSM and `dnf` endpoints).
- `aws_instance`: AL2023 AMI, `iam_instance_profile`, **no `key_name`**, `associate_public_ip_address = true`, `metadata_options { http_tokens = "required" }`, and a `root_block_device` with `encrypted = true`, `volume_type = "gp3"` and a 20 GB size.
- `user_data` rendered from `user_data.sh.tftpl` (see below).

### `user_data.sh.tftpl` (INF-8)

1. `dnf install -y docker`, then `systemctl enable --now docker`.
2. Ensure the SSM Agent is enabled and running (`systemctl enable --now amazon-ssm-agent`). AL2023 ships with it installed.
3. Create `/opt/shipit` for the deploy script and state file.
4. Write `deploy.sh` into `/opt/shipit/deploy.sh` (embedded from `scripts/deploy.sh`) and `chmod 750`.
5. Verify ECR login capability: `aws ecr get-login-password --region ... | docker login ...`. Log the result to `/var/log/shipit-bootstrap.log`.

> **Trade-off:** embedding `deploy.sh` in user data means a script change replaces the instance (`user_data_replace_on_change = true`). This is acceptable for a demo, and I'll document it. The alternative is a later enhancement where the workflow ships the script over SSM.

### `iam.tf` (INF-4, 7)

**EC2 instance role** (trust: `ec2.amazonaws.com`)

- AWS managed `AmazonSSMManagedInstanceCore`.
- Inline policy: `ecr:GetAuthorizationToken` on `*` (a required exception), plus `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer` and `ecr:BatchCheckLayerAvailability` on **this repository's ARN only**.
- `aws_iam_instance_profile`.

**GitHub Actions role** (trust in `oidc.tf`). Inline policy:

- `ecr:GetAuthorizationToken` on `*` (required exception).
- ECR push actions (`BatchCheckLayerAvailability`, `InitiateLayerUpload`, `UploadLayerPart`, `CompleteLayerUpload`, `PutImage`, and `BatchGetImage` if needed) on **this repo's ARN only**.
- `ssm:SendCommand` limited to **this instance's ARN** and the **`AWS-RunShellScript` document ARN**.
- `ssm:GetCommandInvocation` and `ssm:ListCommandInvocations` for reading results. Resource-level scoping for these may not be supported, so I'll verify against the docs and document any `*` as an exception.

### `oidc.tf` (INF-5, 6)

- `aws_iam_openid_connect_provider` for `https://token.actions.githubusercontent.com` with `client_id_list = ["sts.amazonaws.com"]`. It is skipped, or switched to a data source, if Phase 0.5 finds an existing one.
- GitHub Actions role trust policy, using `sts:AssumeRoleWithWebIdentity`:
  - `token.actions.githubusercontent.com:aud` equals `sts.amazonaws.com`
  - `token.actions.githubusercontent.com:sub` equals `repo:${var.github_owner}/${var.github_repo}:ref:refs/heads/${var.github_branch}`

### `outputs.tf` (INF-10)

`instance_public_ip`, `instance_id` (needed by the workflow), `ecr_repository_url`, `github_actions_role_arn`, `aws_region`.

### Exit criteria

`terraform fmt -check`, `terraform init`, `terraform validate` all pass. `terraform plan` is saved and **reviewed with the user**. Nothing is applied.

---

## 5. Phase 4: Pipeline and deploy script

### `scripts/deploy.sh` (on EC2, DEP-1 to DEP-8)

Usage: `deploy.sh deploy <image-uri>` or `deploy.sh rollback`. Bash with `set -euo pipefail`.

Constants: container `shipit` (live, port 80 → 8000), candidate `shipit-candidate` (port 8001 → 8000), state file `/opt/shipit/state` with `current=<uri>` and `previous=<uri>`.

**`deploy <image-uri>`**

1. Parse the tag (the commit SHA) from the URI. Log in to ECR using the instance role. (DEP-2)
2. **Idempotency**: if the URI equals `current` and the live container is running and healthy, log "already deployed" and exit 0. (DEP-6)
3. `docker pull` the image. (DEP-3)
4. Remove any stale `shipit-candidate`. Start the candidate on port 8001 with `-e GIT_SHA=<sha>`.
5. Poll `http://127.0.0.1:8001/health` (about 10 tries, 2 s apart).
   - **Fail**: print `docker logs`, remove the candidate, **exit 1**. The live container was never touched. State is unchanged. (DEP-4, DEP-8, §5.2)
6. **Pass**: remove the candidate and stop/remove the live container, then start the new container on port 80 as `shipit` with `--restart unless-stopped`.
7. Poll `http://127.0.0.1:80/health`.
   - **Fail**: remove the broken container, restart `previous` (the old `current`) on port 80, **exit 1**. This covers the narrow window where the new container passed on 8001 but failed on 80.
   - **Pass**: write the state file. `previous = old current`, `current = new`. It is updated **only after success**. (DEP-5)
8. `docker image prune` for old images (keeps disk use small).

**`rollback`**: read `previous` from the state and run the `deploy` flow on it. Exit non-zero if there is no previous. (DEP-7)

Writes to the state file are atomic (temp file plus `mv`).

### `.github/workflows/deploy.yml` (CI-1 to CI-6)

- Trigger: `push` to `main`. `permissions: id-token: write, contents: read`. `concurrency: group: deploy, cancel-in-progress: false`.
- Variables (repository variables, not secrets): `AWS_ROLE_ARN`, `AWS_REGION`, `INSTANCE_ID`, `ECR_REPOSITORY`.
- **Job 1 `test-and-build`**: checkout, `setup-python`, install `requirements-dev.txt`, `pytest`, `aws-actions/configure-aws-credentials` (OIDC), `aws-actions/amazon-ecr-login`, `docker build`, tag with `${{ github.sha }}`, push. Output: `image_uri`.
- **Job 2 `deploy`** (`needs: test-and-build`): configure credentials again, then `aws ssm send-command` with `AWS-RunShellScript` against `INSTANCE_ID`, running `/opt/shipit/deploy.sh deploy <image_uri>`. Then `aws ssm wait command-executed`, fetch `get-command-invocation`, print stdout/stderr, and **fail unless `Status == Success`**. (CI-4)
- Actions pinned to a major version at least. No AWS keys anywhere.

### Exit criteria

- `actionlint` (or at least a YAML parse) passes. `shellcheck scripts/deploy.sh` passes. `bash -n` passes.
- A local dry run of the deploy script's logic, using local Docker as a stand-in where practical (build a good image and a deliberately failing image, and check the swap and failure behavior).
- IAM review: no `*` actions or resources except the documented exceptions.
- Secret scan finds nothing.

---

## 6. Phase 5: Apply (**needs explicit approval**)

1. Re-confirm the Region, plan eligibility and the saved plan with the user.
2. `terraform apply`, and capture the outputs.
3. Wait for the instance to register in SSM (`aws ssm describe-instance-information`) and for user data to finish. If the agent has not registered, check `/var/log/cloud-init-output.log` through an SSM command.
4. Record the outputs in the README (placeholders only, with no real IDs committed).

> The instance and ECR repository must exist **before** the first push, or the workflow fails.

## 7. Phase 6: First deploy

1. Set the GitHub repository variables from the Terraform outputs (`gh variable set ...`).
2. Push to `main`.
3. Watch the workflow with `gh run watch`.
4. `curl http://<public-ip>/health` and `/version` (the SHA should match `git rev-parse HEAD`).

## 8. Phase 7: Verify and record

| Acceptance criterion | How we check it |
|---|---|
| 1. pytest passes locally and in CI | Local run, and the green workflow |
| 2. Image builds, non-root, healthy | `docker inspect`, `docker exec id` |
| 3. `fmt -check` and `validate` pass | Run both |
| 4. Push to `main` gives a full automated run | Make a trivial commit, watch it end live |
| 5. `/version` returns the latest SHA | `curl` and compare to `git rev-parse HEAD` |
| 6. Broken deploy fails the workflow and the old version keeps serving | Push a commit whose `/health` fails. The workflow goes red, and `/version` still returns the old SHA. Then revert it. |
| 7. Rollback restores the previous tag | `aws ssm send-command ... deploy.sh rollback`, then check `/version` |
| 8. Port 22 closed, no key pair | `aws ec2 describe-instances` (`KeyName` empty), security group rules, and a failed connection test to port 22 |
| 9. No secrets, keys or state files in the repo | `git ls-files` check plus a secret scan (`gitleaks`, or a grep for `AKIA`, `tfstate` and `.tfvars`) |
| 10. IAM review | Read every policy and list the exceptions |
| 11. Destroy leaves nothing | Phase 8 listing |

Also capture the screenshots and demo video material the PRD mentions (green workflow, `/version`, the failed deploy and the rollback).

## 9. Phase 8: Teardown (**needs explicit approval**)

1. Ask the user whether to destroy now or keep the stack running.
2. `terraform destroy`.
3. Verify nothing remains: `describe-instances`, `describe-repositories`, IAM roles/instance profiles/OIDC provider with the project name or tag, and security groups. Also check for stray EBS volumes and Elastic IPs.
4. Remind the user to remove the GitHub repository variables and to check the Billing console.

---

## 10. README outline (written during Phases 4-7)

1. What ShipIt is, with the architecture diagram (Mermaid, from the PRD).
2. Prerequisites and Region.
3. Setup: configure `terraform.tfvars` (not committed), `terraform apply`, and set the GitHub variables.
4. How a deploy works (flow and the Option B swap, with the known 1-3 s gap).
5. Testing locally (pytest, Docker).
6. Rollback (the SSM command).
7. Teardown and cost notes.
8. Security design (OIDC scope, no SSH, least privilege, IMDSv2, encryption).
9. Known limitations (HTTP only, one instance, brief swap gap, local state) and future work.

## 11. Repository layout and `.gitignore`

Layout is as in PRD §7, plus `plan.md`, `requirements-dev.txt` and `app/__init__.py`.

`.gitignore` must cover: `*.tfstate*`, `.terraform/`, `*.tfvars`, `.env*`, `__pycache__/`, `.venv/`, `.pytest_cache/`, and the `.terraform.lock.hcl` question (this one **is** committed, since it pins provider versions).

## 12. Risks and watch-points (beyond PRD §10)

| Risk | Mitigation |
|---|---|
| No default VPC in the Region | Check in Phase 0.4, and add a minimal VPC to the scope if needed |
| `t3.micro` not eligible | Check in Phase 0.3 before any apply |
| SSM Agent slow to register after boot | Poll `describe-instance-information` before the first deploy |
| User-data change replaces the instance | Documented. Use `user_data_replace_on_change` knowingly. |
| First push before infrastructure exists | Order is fixed: apply first (Phase 5), then push (Phase 6) |
| ECR repo cannot be destroyed with images in it | `force_delete = true` |
| Sudden "Access Denied" on a previously working call | Ask about the spend limit and check AWS Settings > Billing |
| 1 GB RAM while two containers briefly run (candidate plus live) | Single uvicorn worker. The footprint is small. |
| Public-repo exposure | Secret scan before the first push, and no real account IDs in committed files |

## 13. Remaining open items

1. User confirms the Region in AWS Settings (Phase 0.2).
2. `t3.micro` eligibility (0.3) and default-VPC presence (0.4) are unchecked.
3. User approves the three small deviations in section 0.
4. Explicit approval is needed before Phase 5 (apply) and Phase 8 (destroy).
