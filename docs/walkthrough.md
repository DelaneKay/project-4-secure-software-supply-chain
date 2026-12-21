# Project 4 — My step-by-step secure software supply chain lab walkthrough

> Repository copy. AWS account identifiers use placeholders in configuration excerpts. Replace these with your own values before using the examples. Workflow and pull request IDs point to the recorded lab runs.

I built and assessed OWASP Juice Shop in GitHub Actions to demonstrate how a source revision becomes a container image with an inventory, vulnerability evidence and signed build records. I kept the vulnerable application as the specimen for the release gate. A separate workflow demonstrated signing and verification.

**How to follow this.** The numbered steps follow the implementation order. Each command block is an operation or a related group to run together. Historical trials explain earlier decisions. For a reproduction of the final workflow, use the checked-in files and the pinned references below. Run resource-changing Terraform commands only after reviewing the plan for your account.

**Where commands run.** Unless indicated otherwise, I ran Bash from the Project 4 repository in Ubuntu WSL. Docker Desktop supplied the daemon. PowerShell was used only for host connectivity diagnostics. Commands in YAML `run:` blocks execute on GitHub-hosted runners.

**Prerequisites.** Git, a GitHub repository, Ubuntu WSL, Docker Desktop with WSL integration, AWS CLI with a short-lived lab session, Terraform, GitHub CLI and jq. The lab region was `us-east-1`.

## How my security studies shaped this lab

I applied the same least-privilege and verification principles from my earlier secure CI/CD project to the container artifact itself. I wanted evidence that tied the build to a source record, proof that the AWS publisher used temporary credentials and a workflow result that showed a failed control could block release. I treated tool output as evidence with a specific scope. A unit test, a scan result and a verified attestation each answer a different question.

## The security principles I built into the lab

| Principle | Lab control |
| --- | --- |
| Reviewed build inputs | Track root and frontend lockfiles, use npm ci and reference base images by digest. |
| Short-lived scoped identity | Exchange a GitHub OIDC token for an AWS role session and scope image actions to the lab repository. |
| Separation of duties | Keep infrastructure apply, image scanning and publishing separate. |
| Fail closed with evidence | Fail the scan step on High or Critical findings with fixes and preserve the JSON report and SBOM. |
| Verify artifact identity | Sign and verify build provenance and the SBOM predicate against the same OCI manifest bytes. |
| Evidence before claims | Distinguish a blocked publish, tested role assumption, successful signature verification and an untested ECR-to-ECS path. |

## Why I used each tool

| Tool | Job in the lab |
| --- | --- |
| Docker Desktop, Docker CLI and Buildx | Build locally, smoke-test on loopback and export an OCI image in CI. |
| npm and lockfiles | Resolve both application dependency graphs and reproduce the chosen versions. |
| GitHub Actions and Gitleaks | Run hosted checks and scan for committed secrets. |
| Trivy | Produce image vulnerability JSON and enforce the configured severity gate. |
| CycloneDX npm | Generate the build's package inventory and include it in the image. |
| Terraform, S3, IAM and ECR | Manage remote state, scoped OIDC roles and the private immutable registry. |
| GitHub artifact attestations and GitHub CLI | Sign provenance and CycloneDX predicates and verify the builder identity and subject digest. |

## Contents

- [01. Connect Docker Desktop to Ubuntu WSL](#setup)
- [02. Make dependency resolution reviewable](#lockfiles)
- [03. Pin the build inputs and smoke-test the image](#pins)
- [04. Add the pull-request secret scan](#gitleaks)
- [05. Bootstrap the Terraform foundation](#state)
- [06. Provision ECR from trusted GitHub Actions](#foundation)
- [07. Read the Trivy report and trace dependencies](#triage)
- [08. Check a targeted proxy dependency override](#proxy)
- [09. Isolate the base-image and lockfile changes](#comparison)
- [10. Publish the SBOM and Trivy report](#sbom)
- [11. Separate ECR publishing from Terraform administration](#publisher)
- [12. Prove that a failed scan blocks release](#gate)
- [13. Sign and verify the OCI manifest and its SBOM](#provenance)
- [Troubleshooting](#troubleshooting)
- [Evidence and completion](#evidence-and-completion)

## Trust boundaries

A pull request (PR) is a proposal to merge changes from one branch into another. It lets reviewers inspect the changes and check automated test results before merging. GitHub assigns each pull request a number within the repository.

| Boundary | How I checked it |
| --- | --- |
| WSL to Docker Desktop | Docker client and server information plus a loopback-only HTTP smoke test. |
| Pull request to trusted execution | PR jobs can report findings. The publisher requires manual dispatch on master and scan success. |
| GitHub Actions to AWS | Exact OIDC subject and audience, protected environment, scoped role and a verified STS identity. |
| Build to publish | Transfer the same scanned image only after success. The failed run skipped the transfer and publisher. |
| Attestation to image | Hash the raw manifest, then verify the bundle against that digest and the intended signer workflow. |

## Step-by-step walkthrough

I built OWASP Juice Shop as a deliberately vulnerable lab image. The original goal was to trace a reviewed source revision through a hosted build, scanning, an SBOM, signed provenance, ECR, and deployment of the verified digest to ECS Fargate. The lab ultimately demonstrated the release gate with the vulnerable image. The ECR push and ECS deployment remain open.

<a id="setup"></a>

## 01. Connect Docker Desktop to Ubuntu WSL

I enabled Docker Desktop WSL integration for Ubuntu and checked the CLI, Compose, and daemon. The server section of docker info confirmed the connection to Docker Desktop on WSL2. From the lab checkout I checked which npm settings prevented lockfiles and where installation happened.

### Commands

```bash
docker --version
docker compose version
docker info
cat juice-shop/.npmrc juice-shop/frontend/.npmrc
git check-ignore -v juice-shop/package-lock.json juice-shop/frontend/package-lock.json
grep -nE '"(postinstall|engines)"|npm install' juice-shop/package.json juice-shop/frontend/package.json
cat juice-shop/Dockerfile
```

```bash
git branch --show-current
git status --short
git remote -v
git log -1 --oneline
```

I used Ubuntu inside WSL for Bash and the Docker CLI. The Linux CLI talked to Docker Desktop's daemon. Compose was a prerequisite check. The build itself used the Dockerfile directly.



<a id="lockfiles"></a>

## 02. Make dependency resolution reviewable

Both npm configurations disabled lockfiles and both ignore files excluded them. I set package-lock=true, removed those ignore entries, and generated npm lockfiles for the application and frontend. I changed the frontend postinstall from npm install to npm ci. The first Docker change used npm ci --omit=dev and dropped npm dedupe. The later build installed the locked build tools before pruning development dependencies. [Pull request #5 (PR #5)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/5) added lockfiles for both Juice Shop and its frontend so repeated builds could install the same dependency versions.

### Commands

```bash
git switch -c lab-4-dependency-lockfiles
(cd juice-shop && npm install --package-lock-only --ignore-scripts)
(cd juice-shop/frontend && npm install --package-lock-only --ignore-scripts)
git check-ignore -v juice-shop/package-lock.json juice-shop/frontend/package-lock.json
git --no-pager diff -- juice-shop/package.json juice-shop/Dockerfile
git status --short
git add -- juice-shop/{.gitignore,.npmrc,Dockerfile,package.json,package-lock.json} juice-shop/frontend/{.gitignore,.npmrc,package-lock.json}
git diff --cached --check
git commit -m "Use npm lockfiles for Juice Shop builds"
git push -u origin lab-4-dependency-lockfiles
```

### Verify the generated lockfiles

```bash
node - <<'NODE'
for (const path of ['./juice-shop/package-lock.json', './juice-shop/frontend/package-lock.json']) {
  const lock = require(path);
  console.log(path, lock.name, lock.lockfileVersion, Object.keys(lock.packages).length);
}
NODE
```

Both files used lockfile format 3. The initial captures listed 1,249 root and 832 frontend package entries. The files initially appeared as untracked and then staged additions. Git's first commit failed with an unknown author. I configured the intended identity for this repository, then committed and pushed the branch.

```bash
git config --local user.name "YOUR_NAME"
git config --local user.email "YOUR_GITHUB_COMMIT_EMAIL"
git status --short
git log -1 --oneline
git fetch origin
git log --oneline origin/master -3
```



<a id="pins"></a>

## 03. Pin the build inputs and smoke-test the image

I resolved registry index digests for the Node 24 builder and distroless runtime, then pinned the FROM lines. Using the index digest preserved platform selection. I replaced global tool installs with locked project dependencies. The lockfile resolved TypeScript 6.0.3 and CycloneDX npm 4.2.1. The build installed development tools with npm ci --include=dev, generated the SBOM, and pruned with npm prune --omit=dev --ignore-scripts before the runtime copy. I used a loopback-only port for smoke testing.

### Commands

```bash
docker buildx imagetools inspect node:24
docker buildx imagetools inspect gcr.io/distroless/nodejs24-debian13:latest
docker build --pull -t juice-shop-lab4:pinned-inputs juice-shop
docker run -d --rm --name juice-shop-lab4-pinned -p 127.0.0.1:3000:3000 juice-shop-lab4:pinned-inputs
curl -fsS -o /dev/null -w 'HTTP %{http_code}\n' http://127.0.0.1:3000/
docker logs --tail 20 juice-shop-lab4-pinned
docker stop juice-shop-lab4-pinned
```

### Check the tool versions from the lockfile

```bash
node - <<'NODE'
const lock = require('./juice-shop/package-lock.json');
for (const name of ['typescript', '@cyclonedx/cyclonedx-npm']) {
  console.log(name, lock.packages[`node_modules/${name}`]?.version);
}
NODE
```

The pinned Docker build finished and the local smoke test returned HTTP 200. Alchemy and the local LLM warnings concerned optional application features. The test required the server to start and respond on loopback.

<details>
<summary>juice-shop/Dockerfile</summary>

```dockerfile
FROM node:24@sha256:9d266751ca3d7fdbe651c878ffd5ad0a42fed49a18c283509267c97f025b7496 AS installer
COPY . /juice-shop
WORKDIR /juice-shop
RUN npm ci --include=dev
RUN rm -rf frontend/node_modules
RUN rm -rf frontend/.angular
RUN rm -rf frontend/src/assets
RUN mkdir logs
RUN chown -R 65532 logs
RUN chgrp -R 0 ftp/ frontend/dist/ logs/ data/ i18n/
RUN chmod -R g=u ftp/ frontend/dist/ logs/ data/ i18n/
RUN rm ftp/legal.md || true
RUN rm i18n/*.json || true

# Generate the application SBOM using the locked build tool.
RUN npm run sbom
# Remove build-only packages before copying to the runtime image.
RUN npm prune --omit=dev --ignore-scripts

FROM gcr.io/distroless/nodejs24-debian13@sha256:24bc0fe0225c7518f202a822587dad74fe143b96326b81fe5cc08c1df8bed03e
ARG BUILD_DATE
ARG VCS_REF
LABEL maintainer="Bjoern Kimminich <bjoern.kimminich@owasp.org>" \
    org.opencontainers.image.title="OWASP Juice Shop" \
    org.opencontainers.image.description="Probably the most modern and sophisticated insecure web application" \
    org.opencontainers.image.authors="Bjoern Kimminich <bjoern.kimminich@owasp.org>" \
    org.opencontainers.image.vendor="Open Worldwide Application Security Project" \
    org.opencontainers.image.documentation="https://help.owasp-juice.shop" \
    org.opencontainers.image.licenses="MIT" \
    org.opencontainers.image.version="20.4.0-SNAPSHOT" \
    org.opencontainers.image.url="https://owasp-juice.shop" \
    org.opencontainers.image.source="https://github.com/juice-shop/juice-shop" \
    org.opencontainers.image.revision=$VCS_REF \
    org.opencontainers.image.created=$BUILD_DATE
WORKDIR /juice-shop
COPY --from=installer --chown=65532:0 /juice-shop .
USER 65532
EXPOSE 3000
CMD ["/juice-shop/build/app.js"]
```

</details>

<a id="gitleaks"></a>

## 04. Add the pull-request secret scan

I added Gitleaks to GitHub Actions and pinned the actions to reviewed commits. The peeled tag points at the commit for an annotated tag. Workflow run 50639307046 passed the secret scan.

### Commands

```bash
git ls-remote https://github.com/actions/checkout.git 'refs/tags/v4' 'refs/tags/v4^{}'
git ls-remote https://github.com/gitleaks/gitleaks-action.git 'refs/tags/v2' 'refs/tags/v2^{}'
```



<details>
<summary>.github/workflows/lab4-gitleaks.yml</summary>

```yaml
name: Lab 4 secret scan

on:
  pull_request:
  workflow_dispatch:

permissions:
  contents: read
  pull-requests: read

jobs:
  gitleaks:
    name: Gitleaks
    runs-on: ubuntu-latest

    steps:
      - name: Check out repository
        uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6
        with:
          fetch-depth: 0
          persist-credentials: false

      - name: Scan for secrets
        uses: gitleaks/gitleaks-action@e0c47f4f8be36e29cdc102c57e68cb5cbf0e8d1e # v3
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}
          GITLEAKS_ENABLE_COMMENTS: "false"
          GITLEAKS_ENABLE_UPLOAD_ARTIFACT: "false"
          GITLEAKS_ENABLE_SUMMARY: "false"
```

</details>

<a id="state"></a>

## 05. Bootstrap the Terraform foundation

I used the mds-devsecops-lab profile in us-east-1 for bootstrap. The foundation plan proposed a private ECR repository with immutable tags and scanning on push. I committed provider locks, excluded local Terraform state and downloads, and removed the hard-coded provider profile so CI could use OIDC. The bootstrap stack created the versioned, encrypted S3 state bucket with all four public-access blocks enabled. I retained a local recovery copy, migrated bootstrap state, and verified that the resulting plan showed no changes with state locking active.

### Commands

```bash
aws configure list-profiles
aws configure get region --profile mds-devsecops-lab
export AWS_PROFILE=mds-devsecops-lab
terraform -chdir=terraform/foundation fmt
terraform -chdir=terraform/foundation init
terraform -chdir=terraform/foundation validate
terraform -chdir=terraform/foundation plan
terraform -chdir=terraform/bootstrap plan -out=bootstrap.tfplan
terraform -chdir=terraform/bootstrap apply bootstrap.tfplan
# After configuring the S3 backend and preserving a recovery copy
terraform -chdir=terraform/bootstrap init -migrate-state
terraform -chdir=terraform/bootstrap state list
terraform -chdir=terraform/bootstrap plan
aws s3api get-bucket-versioning --bucket "$LAB4_BUCKET"
aws s3api get-public-access-block --bucket "$LAB4_BUCKET"
aws s3api get-bucket-encryption --bucket "$LAB4_BUCKET"
```

### Protect state and keep provider selections

```bash
git check-ignore -v terraform/foundation/.terraform/ terraform/foundation/terraform.tfstate
git status --short --untracked-files=all
aws sts get-caller-identity --profile mds-devsecops-lab
aws iam list-open-id-connect-providers --profile mds-devsecops-lab
```

I staged the Terraform source and `.terraform.lock.hcl`. I excluded Terraform's working directory, state and saved plans. The existing provider was shared with earlier labs. The existing Project 3 roles remained separate. I saved a nonempty recovery copy before migration and used the post-migration state listing and no-change plan to verify the backend.

<details>
<summary>terraform/bootstrap/main.tf</summary>

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "terraform_state" {
  bucket = "lab4-tfstate-${data.aws_caller_identity.current.account_id}"

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Project = "devsecops-lab-4"
    Purpose = "terraform-state"
  }
}

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "state_bucket_name" {
  value       = aws_s3_bucket.terraform_state.id
  description = "Bucket for Lab 4 pipeline Terraform state."
}
```

</details>

<details>
<summary>terraform/foundation/backend.tf</summary>

```hcl
terraform {
  backend "s3" {
    region       = "us-east-1"
    key          = "foundation/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
```

</details>

<a id="foundation"></a>

## 06. Provision ECR from trusted GitHub Actions

I reused the GitHub OIDC provider and examined the subject claim without logging a token. The master ref and lab4-apply environment produced different subjects. AWS trust checked both the sts.amazonaws.com audience and the exact environment subject. I set LAB4_APPLY_ROLE_ARN in the protected GitHub environment. An early credentials step failed because the role input was absent. After setting it, the identity check passed. The trusted plan initialized remote state and ran Terraform. The apply workflow generated and applied a saved plan. The ECR API confirmed lab4-juice-shop with IMMUTABLE tags and scan on push. I also updated the pinned AWS credentials and Terraform setup actions used by CI.

### Commands

```bash
aws iam list-roles --profile mds-devsecops-lab
aws iam get-role --role-name project-4-terraform-apply-role --profile mds-devsecops-lab
terraform plan -no-color -input=false -out=foundation.tfplan
terraform apply -no-color -input=false foundation.tfplan
aws ecr describe-repositories --profile mds-devsecops-lab --region us-east-1 --repository-names lab4-juice-shop --query 'repositories[].[repositoryName,imageScanningConfiguration.scanOnPush,imageTagMutability]' --output table
```

### Inspect the AWS identity from the runner

```bash
gh workflow run lab4-aws-identity.yml --ref master
gh workflow run lab4-foundation-plan.yml --ref master
gh workflow run lab4-foundation-apply.yml --ref master
```

Run the apply workflow after reviewing its purpose and approving the protected environment when prompted. The files below are the committed configuration. On a fresh account, substitute the repository and account values and bootstrap the backend first. The diagnostic workflow printed the OIDC subject claim only.

<details>
<summary>terraform/foundation/main.tf</summary>

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

resource "aws_ecr_repository" "juice_shop" {
  name                 = "lab4-juice-shop"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Project = "devsecops-lab-4"
    Purpose = "software-supply-chain"
  }
}

output "ecr_repository_url" {
  description = "Private ECR repository URL for the lab image."
  value       = aws_ecr_repository.juice_shop.repository_url
}
```

</details>

<details>
<summary>.github/workflows/lab4-foundation-plan.yml</summary>

```yaml
name: Lab 4 foundation plan

on:
  workflow_dispatch:

permissions: {}

jobs:
  plan:
    if: github.ref == 'refs/heads/master'
    runs-on: ubuntu-latest
    environment: lab4-apply

    permissions:
      contents: read
      id-token: write

    defaults:
      run:
        working-directory: terraform/foundation

    steps:
      - name: Check out repository
        uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6
        with:
          persist-credentials: false

      - name: Install Terraform
        uses: hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e # v4.0.1
        with:
          terraform_version: 1.16.6
          terraform_wrapper: false

      - name: Assume Lab 4 role using OIDC
        uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6.3.0
        with:
          role-to-assume: ${{ vars.LAB4_APPLY_ROLE_ARN }}
          aws-region: us-east-1

      - name: Initialize remote state
        shell: bash
        run: |
          account_id="$(aws sts get-caller-identity --query Account --output text)"
          terraform init \
            -lockfile=readonly \
            -backend-config="bucket=lab4-tfstate-${account_id}"

      - name: Plan foundation
        run: terraform plan -no-color -input=false
```

</details>

<details>
<summary>.github/workflows/lab4-foundation-apply.yml</summary>

```yaml
name: Lab 4 foundation apply

on:
  workflow_dispatch:

permissions: {}

concurrency:
  group: lab4-foundation-terraform
  cancel-in-progress: false

jobs:
  apply:
    if: github.ref == 'refs/heads/master'
    runs-on: ubuntu-latest
    environment: lab4-apply

    permissions:
      contents: read
      id-token: write

    defaults:
      run:
        working-directory: terraform/foundation

    steps:
      - name: Check out repository
        uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6
        with:
          persist-credentials: false

      - name: Install Terraform
        uses: hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e # v4.0.1
        with:
          terraform_version: 1.16.6
          terraform_wrapper: false

      - name: Assume Lab 4 role using OIDC
        uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6.3.0
        with:
          role-to-assume: ${{ vars.LAB4_APPLY_ROLE_ARN }}
          aws-region: us-east-1

      - name: Initialize remote state
        shell: bash
        run: |
          account_id="$(aws sts get-caller-identity --query Account --output text)"
          terraform init \
            -lockfile=readonly \
            -backend-config="bucket=lab4-tfstate-${account_id}"

      - name: Create fresh plan
        run: terraform plan -no-color -input=false -out=foundation.tfplan

      - name: Apply the plan
        run: terraform apply -no-color -input=false foundation.tfplan
```

</details>

### Remote bootstrap state, Terraform checks and trust configuration

These are the committed files for the remaining bootstrap and validation steps. Configure a fresh bootstrap with local state first when the S3 bucket still needs to be created.

<details>
<summary>terraform/bootstrap/backend.tf</summary>

```hcl
terraform {
  backend "s3" {
    region       = "us-east-1"
    key          = "bootstrap/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
```

</details>

<details>
<summary>terraform/bootstrap/github-apply-role.tf</summary>

```hcl
locals {
  github_oidc_provider = "token.actions.githubusercontent.com"

  github_apply_subject = "repo:DelaneKay@59389630/project-4-secure-software-supply-chain@1453914726:environment:lab4-apply"
}

data "aws_iam_policy_document" "github_apply_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type = "Federated"
      identifiers = [
        "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${local.github_oidc_provider}"
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_provider}:sub"
      values   = [local.github_apply_subject]
    }
  }
}

resource "aws_iam_role" "github_apply" {
  name               = "project-4-terraform-apply-role"
  assume_role_policy = data.aws_iam_policy_document.github_apply_trust.json

  tags = {
    Project = "devsecops-lab-4"
    Purpose = "terraform-apply"
  }
}
```

</details>

<details>
<summary>terraform/bootstrap/github-apply-permissions.tf</summary>

```hcl
data "aws_partition" "current" {}

locals {
  foundation_state_key = "foundation/terraform.tfstate"

  ecr_repository_arn = "arn:${data.aws_partition.current.partition}:ecr:us-east-1:${data.aws_caller_identity.current.account_id}:repository/lab4-juice-shop"
}

data "aws_iam_policy_document" "github_apply_permissions" {
  statement {
    sid       = "ListFoundationState"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.terraform_state.arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["foundation/*"]
    }
  }

  statement {
    sid    = "ReadWriteFoundationState"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject"
    ]
    resources = [
      "${aws_s3_bucket.terraform_state.arn}/${local.foundation_state_key}"
    ]
  }

  statement {
    sid    = "ManageFoundationLock"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject"
    ]
    resources = [
      "${aws_s3_bucket.terraform_state.arn}/${local.foundation_state_key}.tflock"
    ]
  }

  statement {
    sid       = "DescribeRepositories"
    effect    = "Allow"
    actions   = ["ecr:DescribeRepositories"]
    resources = ["*"]
  }

  statement {
    sid    = "ManageLabRepository"
    effect = "Allow"
    actions = [
      "ecr:CreateRepository",
      "ecr:DeleteRepository",
      "ecr:DescribeImages",
      "ecr:ListTagsForResource",
      "ecr:PutImageScanningConfiguration",
      "ecr:PutImageTagMutability",
      "ecr:TagResource",
      "ecr:UntagResource"
    ]
    resources = [local.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "github_apply" {
  name   = "lab4-foundation-terraform"
  role   = aws_iam_role.github_apply.id
  policy = data.aws_iam_policy_document.github_apply_permissions.json
}
```

</details>

<details>
<summary>.github/workflows/lab4-terraform-checks.yml</summary>

```yaml
name: Lab 4 Terraform checks

on:
  pull_request:
    paths:
      - "terraform/**"
      - ".github/workflows/lab4-terraform-checks.yml"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  validate:
    name: Validate Terraform
    runs-on: ubuntu-latest

    strategy:
      fail-fast: false
      matrix:
        directory:
          - terraform/bootstrap
          - terraform/foundation

    defaults:
      run:
        working-directory: ${{ matrix.directory }}

    steps:
      - name: Check out repository
        uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6
        with:
          persist-credentials: false

      - name: Install Terraform
        uses: hashicorp/setup-terraform@dfe3c3f87815947d99a8997f908cb6525fc44e9e # v4.0.1
        with:
          terraform_version: 1.16.6
          terraform_wrapper: false

      - name: Check formatting
        run: terraform fmt -check -recursive

      - name: Initialize without backend
        run: terraform init -backend=false -lockfile=readonly

      - name: Validate configuration
        run: terraform validate
```

</details>

<details>
<summary>.github/workflows/lab4-oidc-subject.yml</summary>

```yaml
name: Lab 4 OIDC subject diagnostic

on:
  workflow_dispatch:

permissions: {}

jobs:
  inspect-subject:
    runs-on: ubuntu-latest
    environment: lab4-apply

    permissions:
      id-token: write

    steps:
      - name: Show OIDC subject only
        shell: bash
        run: |
          python3 - <<'PY'
          import base64
          import json
          import os
          import urllib.parse
          import urllib.request

          url = os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"]
          separator = "&" if "?" in url else "?"
          url += separator + urllib.parse.urlencode({"audience": "sts.amazonaws.com"})

          request = urllib.request.Request(
              url,
              headers={
                  "Authorization": "Bearer " + os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]
              },
          )

          with urllib.request.urlopen(request) as response:
              token = json.load(response)["value"]

          payload = token.split(".")[1]
          payload += "=" * (-len(payload) % 4)
          claims = json.loads(base64.urlsafe_b64decode(payload))
          print("OIDC subject:", claims["sub"])
          PY
```

</details>

<a id="triage"></a>

## 07. Read the Trivy report and trace dependencies

The CI scan kept a JSON report for High and Critical findings with known fixes. The first report contained 28 findings, including nine for the runtime tar 6.2.1 nested under sqlite3 5.1.7. The top-level tar was development-only at that stage. The sqlite3 6.0.1 trial moved the runtime dependency to tar 7.x, the rebuilt service returned HTTP 200, and the next report had 19 findings. I also traced the two jsonwebtoken versions to the direct application dependency and express-jwt. I left that application behavior outside the dependency trials.

### Commands

```bash
unzip -l /path/to/trivy-image-results.zip
jq -r '.Results[] | .Vulnerabilities[]? | [.Severity,.PkgName,.InstalledVersion,.FixedVersion,.VulnerabilityID] | @tsv' trivy-image-results.json
npm view sqlite3@6.0.1 dependencies engines --json
npm ls --prefix juice-shop tar jsonwebtoken --all --package-lock-only
# Regenerate the lockfile after setting the direct sqlite3 version
(cd juice-shop && npm pkg set dependencies.sqlite3=6.0.1 && npm install --package-lock-only --ignore-scripts)
docker build -t juice-shop-lab4:sqlite-trial juice-shop
```

### Compare like-for-like artifacts

```bash
unzip -l "$BEFORE_ZIP"
unzip -l "$AFTER_ZIP"
unzip -p "$BEFORE_ZIP" trivy-image-results.json > before.json
unzip -p "$AFTER_ZIP" trivy-image-results.json > after.json
for report in before.json after.json; do
  jq -r '.Results[].Vulnerabilities[]? | [.Severity,.PkgName,.InstalledVersion,.VulnerabilityID] | @tsv' "$report" | sort > "$report.tsv"
done
diff -u before.json.tsv after.json.tsv
```

Set the two ZIP paths to artifacts downloaded from the intended GitHub runs. I initially used an assumed filename and hit FileNotFoundError. I listed the Downloads directory to find the real filename. Repeated downloads can add a suffix. I associated each ZIP with its run before comparing counts.



<a id="proxy"></a>

## 08. Check a targeted proxy dependency override

I traced proxy-agent through pac-proxy-agent and get-uri to basic-ftp. The parent releases checked still selected the existing dependency range. I tested a get-uri-scoped override to basic-ftp 6.2.1 across a major-version boundary. The product endpoint returned HTTP 200 and 56 utility tests passed. These checks covered startup and the exercised proxy utility cases. Full FTP and PAC interoperability remained unverified.

### Commands

```bash
npm ls --prefix juice-shop proxy-agent pac-proxy-agent get-uri basic-ftp --all --package-lock-only
npm view proxy-agent version dependencies engines --json
git grep -n proxy-agent -- 'juice-shop/*.ts'
(cd juice-shop && npm pkg set overrides.get-uri.basic-ftp=6.2.1 && npm install --package-lock-only --ignore-scripts)
docker build -t juice-shop-lab4:basic-ftp-trial juice-shop
docker run -d --rm --name juice-shop-basic-ftp-trial -p 127.0.0.1:3002:3000 juice-shop-lab4:basic-ftp-trial
curl -fsS -o /dev/null -w 'HTTP %{http_code}\n' 'http://127.0.0.1:3002/rest/products/search?q='
docker logs --tail 25 juice-shop-basic-ftp-trial
docker stop juice-shop-basic-ftp-trial
```

### Run the utility tests in a disposable container

```bash
docker run --rm \
  -v "$PWD/juice-shop:/src:ro" \
  -w /work \
  node:24@sha256:9d266751ca3d7fdbe651c878ffd5ad0a42fed49a18c283509267c97f025b7496 \
  bash -euc '
    tar -C /src --exclude=./node_modules --exclude=./frontend/node_modules \
      --exclude=./frontend/.angular --exclude=./frontend/dist -cf - . | tar -C /work -xf -
    npm ci --include=dev
    node --import ./test/server/helpers/test-env.mjs --import tsx \
      --test --test-force-exit test/server/utils.unit.test.ts
  '
```

The staged override and lockfile went through a branch and CI. The later report no longer showed the original basic-ftp finding. I kept the compatibility limitation in the evidence.



<a id="comparison"></a>

## 09. Isolate the base-image and lockfile changes

[Pull request #23 (PR #23)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/23) proposed updating the pinned image digests for the Node.js 24 build stage and the distroless runtime stage. The number after # identifies each proposal in the Project 4 repository. A first HTTP request raced startup and returned 000. The retry after the server was listening returned 200. Separately, npm lookups saw 404s or timeouts while curl sometimes reached the registry. A fresh npm cache and a longer Node connection-family attempt timeout verified tar 7.5.24. [Pull request #24 (PR #24)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/24) updated tar from 7.5.23 to 7.5.24. The lockfile recorded the new version, download URL and integrity hash. [Pull request #25 (PR #25)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/25) combined the refreshed base images and tar 7.5.24 in one build to measure their joint effect on the scan. I compared advisory IDs rather than inferring the effect from totals alone.

### Commands

```bash
docker buildx imagetools inspect node:24
docker buildx imagetools inspect gcr.io/distroless/nodejs24-debian13:latest
docker build --pull -t juice-shop-lab4:refreshed-base juice-shop
curl --connect-timeout 10 --max-time 45 -sS -o /dev/null -w 'HTTP %{http_code}\n' https://registry.npmjs.org/tar
export NODE_OPTIONS=--network-family-autoselection-attempt-timeout=3000
npm view tar@7.5.24 version --cache="$(mktemp -d)" --prefer-online
(cd juice-shop && npm update tar --package-lock-only --ignore-scripts --no-audit --no-fund --cache="$(mktemp -d)")
git diff --check
git --no-pager diff -- juice-shop/package-lock.json
```

| December image | High | Critical | Total |
| --- | ---: | ---: | ---: |
| Original baseline | 44 | 5 | 49 |
| [PR #23](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/23), base image refresh | 40 | 5 | 45 |
| [PR #24](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/24), tar update on the older images | 43 | 5 | 48 |
| [PR #25](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/25), both changes | 39 | 5 | 44 |

[PR #24](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/24) isolated the removal of CVE-2026-140242. [PR #25](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/25) also removed four OS finding rows for libc6, libssl3t64 and libzstd1. [PR #23](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/23) had not been merged into master when [PR #24](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/24) was cut, which explained why comparing those two reports alone made the total rise. The integrated result still failed the configured gate.



<a id="sbom"></a>

## 10. Publish the SBOM and Trivy report

[Pull request #26 (PR #26)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/26) added a step to publish the software bill of materials (SBOM) before the scan could fail. The workflow extracted bom.json from a stopped container created from the same local image tag used by Trivy. The SBOM was uploaded before scanning. Trivy completed, created JSON, then returned 1 under the configured gate. The report upload used always(), so the failed check retained its evidence. This run listed 417 CycloneDX 1.6 components and 49 findings on its own image. The 44-finding integration image came from [PR #25](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/25). After these comparison exercises I kept Juice Shop as the scan-only demonstration and stopped dependency changes.

### Commands

```bash
container_id=$(docker create juice-shop-lab4:pr)
trap 'docker rm "$container_id" >/dev/null' EXIT
docker cp "$container_id:/juice-shop/bom.json" ./juice-shop-sbom.json
test -s juice-shop-sbom.json
jq '{bomFormat,specVersion,components:(.components | length)}' juice-shop-sbom.json
```

### Inspect the two JSON files

```bash
jq '{bomFormat,specVersion,components:(.components|length)}' juice-shop-sbom.json
jq -r '[.Results[].Vulnerabilities[]?] | group_by(.Severity)[] | "\(.[0].Severity) \(length)"' trivy-image-results.json
```

The SBOM describes the inventory. The vulnerability report records the scanner's findings for that run. The exit code is a separate signal for GitHub Actions and the publish dependency.



<a id="publisher"></a>

## 11. Separate ECR publishing from Terraform administration

[Pull request #27 (PR #27)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/27) created a dedicated AWS role so GitHub Actions could publish images to the lab repository without using the Terraform administrator role. Its exact OIDC subject was tied to lab4-publish, which was restricted to master. ECR image operations were scoped to lab4-juice-shop, with the authorization token call using the wildcard resource. An early saved plan applied zero changes because master still lacked the file. After merging, I checked that the file existed before saving a fresh plan. I applied the reviewed role and inline policy plan and stored the resulting ARN as the LAB4_PUBLISH_ROLE_ARN environment variable. [Pull request #28 (PR #28)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/28) added a manually triggered identity check. It asked AWS Security Token Service (STS) which role the workflow had assumed. Its successful assumed-role ARN confirmed short-lived credentials for the intended role.

### Commands

```bash
git switch master
git pull --ff-only
git ls-files --error-unmatch terraform/bootstrap/github-ecr-publisher.tf
export AWS_PROFILE=mds-devsecops-lab
terraform -chdir=terraform/bootstrap plan -input=false -out=lab4-ecr-publisher-reviewed.tfplan
# Review the saved plan for the two expected additions before applying.
terraform -chdir=terraform/bootstrap apply lab4-ecr-publisher-reviewed.tfplan
terraform -chdir=terraform/bootstrap output -raw github_ecr_publisher_role_arn
gh workflow run lab4-ecr-identity.yml --ref master
# Executed by the GitHub Actions runner after assuming the role
aws sts get-caller-identity --query Arn --output text
```

In GitHub, I created **Settings → Environments → lab4-publish**, set the deployment branch rule to `master`, and saved the role ARN as an environment variable. In the identity run, the returned ARN contained `assumed-role/project-4-ecr-publisher-role/GitHubActions`. I recorded the role name and outcome. AWS session credentials did not belong in the evidence.

<details>
<summary>terraform/bootstrap/github-ecr-publisher.tf</summary>

```hcl
data "aws_iam_policy_document" "github_ecr_publisher_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type = "Federated"
      identifiers = [
        "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${local.github_oidc_provider}"
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_provider}:sub"
      values   = ["repo:DelaneKay@59389630/project-4-secure-software-supply-chain@1453914726:environment:lab4-publish"]
    }
  }
}

resource "aws_iam_role" "github_ecr_publisher" {
  name               = "project-4-ecr-publisher-role"
  assume_role_policy = data.aws_iam_policy_document.github_ecr_publisher_trust.json
}

data "aws_iam_policy_document" "github_ecr_publisher_permissions" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [local.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "github_ecr_publisher" {
  name   = "publish-lab4-juice-shop"
  role   = aws_iam_role.github_ecr_publisher.id
  policy = data.aws_iam_policy_document.github_ecr_publisher_permissions.json
}

output "github_ecr_publisher_role_arn" {
  value = aws_iam_role.github_ecr_publisher.arn
}
```

</details>

<details>
<summary>.github/workflows/lab4-ecr-identity.yml</summary>

```yaml
name: Lab 4 ECR publisher identity

on:
  workflow_dispatch:

permissions: {}

jobs:
  verify-identity:
    if: github.ref == 'refs/heads/master'
    runs-on: ubuntu-latest
    environment: lab4-publish
    permissions:
      id-token: write

    steps:
      - name: Assume ECR publisher role
        uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6.3.0
        with:
          role-to-assume: ${{ vars.LAB4_PUBLISH_ROLE_ARN }}
          aws-region: us-east-1

      - name: Verify assumed identity
        run: aws sts get-caller-identity --query Arn --output text
```

</details>

<a id="gate"></a>

## 12. Prove that a failed scan blocks release

[Pull request #29 (PR #29)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/29) made a passing Trivy scan a prerequisite for publishing. On a manual run from master, the workflow hands the same image to the publisher only if the scan passes. The publisher alone received the OIDC permission. It would load the same image and use a unique ECR tag composed of commit, run ID and attempt. On run 50656917049 the scan failed, both reports were retained, and the handoff and publisher were skipped. IAM simulation allowed PutImage on the lab repository and implicitly denied a different ARN. That simulation tested policy scope. An actual successful push remains untested.

### Commands

```bash
gh workflow run lab4-image-scan.yml --ref master
gh run view 50656917049 --json event,headBranch,conclusion,jobs
aws iam simulate-principal-policy --profile mds-devsecops-lab \
  --policy-source-arn "$PUBLISH_ROLE_ARN" --action-names ecr:PutImage \
  --resource-arns "$LAB_ECR_REPOSITORY_ARN" "$OTHER_ECR_REPOSITORY_ARN" \
  --query 'EvaluationResults[].ResourceSpecificResults[].[EvalResourceName,EvalResourceDecision]'
```

### Review the run with the event and branch visible

```bash
gh run view 50656917049 --json event,headBranch,conclusion,jobs
gh run download 50656917049 -n juice-shop-sbom -D evidence/release-gate/sbom
gh run download 50656917049 -n trivy-image-results -D evidence/release-gate/trivy
```

The manual `master` event matters. On a PR event the publisher would be skipped even after a successful scan. In this run the eligible event reached a failed scan and the `needs: scan` dependency prevented publication. The artifact archive handed to a publisher is created only after scan success.

<details>
<summary>.github/workflows/lab4-image-scan.yml</summary>

```yaml
name: Lab 4 image scan

on:
  pull_request:
  workflow_dispatch:

permissions:
  contents: read

jobs:
  scan:
    name: Build and scan image
    runs-on: ubuntu-latest

    steps:
      - name: Check out repository
        uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6
        with:
          persist-credentials: false

      - name: Build Juice Shop image
        run: docker build -t juice-shop-lab4:pr juice-shop

      - name: Extract SBOM from Juice Shop image
        run: |
          container_id=$(docker create juice-shop-lab4:pr)
          trap 'docker rm "$container_id" >/dev/null' EXIT
          docker cp "$container_id:/juice-shop/bom.json" ./juice-shop-sbom.json
          test -s juice-shop-sbom.json

      - name: Upload Juice Shop SBOM
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7
        with:
          name: juice-shop-sbom
          path: juice-shop-sbom.json
          if-no-files-found: error
          retention-days: 14

      - name: Scan image with Trivy
        uses: aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25 # v0.36.0
        with:
          scan-type: image
          image-ref: juice-shop-lab4:pr
          scanners: vuln
          format: json
          output: trivy-image-results.json
          severity: HIGH,CRITICAL
          ignore-unfixed: true
          exit-code: "1"

      - name: Save scan report
        if: always()
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7
        with:
          name: trivy-image-results
          path: trivy-image-results.json
          if-no-files-found: warn
          retention-days: 14
      - name: Save the image that passed Trivy
        if: github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/master'
        run: docker save --output juice-shop-image.tar juice-shop-lab4:pr

      - name: Upload image for publishing
        if: github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/master'
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7
        with:
          name: scanned-juice-shop-image
          path: juice-shop-image.tar
          if-no-files-found: error
          retention-days: 1

  publish:
    needs: scan
    if: github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/master'
    runs-on: ubuntu-latest
    environment: lab4-publish
    permissions:
      id-token: write

    steps:
      - name: Download the scanned image
        uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8
        with:
          name: scanned-juice-shop-image

      - name: Load the scanned image
        run: docker load --input juice-shop-image.tar

      - name: Assume ECR publisher role
        uses: aws-actions/configure-aws-credentials@e1253824e5c10ff9df46874f81ed3ec929e19cfd # v6.3.0
        with:
          role-to-assume: ${{ vars.LAB4_PUBLISH_ROLE_ARN }}
          aws-region: us-east-1

      - name: Push image to ECR
        shell: bash
        run: |
          account_id=$(aws sts get-caller-identity --query Account --output text)
          registry="${account_id}.dkr.ecr.us-east-1.amazonaws.com"
          image="${registry}/lab4-juice-shop:${GITHUB_SHA}-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"
          aws ecr get-login-password --region us-east-1 |
            docker login --username AWS --password-stdin "$registry"
          docker tag juice-shop-lab4:pr "$image"
          docker push "$image"
```

</details>

<a id="provenance"></a>

## 13. Sign and verify the OCI manifest and its SBOM

[Pull request #30 (PR #30)](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/30) added a separate manual build on master to sign and verify two records for one image digest. The provenance describes how the image was built, and the SBOM lists its components. Buildx exported a single linux/amd64 OCI image. I used the OCI index to locate its manifest and verified the SHA-256 of the raw manifest bytes. The workflow extracted the embedded CycloneDX SBOM from that build and signed two attestations against the same manifest digest. GitHub CLI verified the signatures and constrained the trusted repository, signer workflow, source ref and predicate type. Both verification steps passed in run 50662775683. This was a separate build and digest from the gated scan run.

### Commands

```bash
gh workflow run lab4-image-attestations.yml --ref master
gh run download 50662775683 -n image-attestation-evidence
sha256sum image-manifest.json
gh attestation verify image-manifest.json \
  --repo DelaneKay/project-4-secure-software-supply-chain \
  --signer-workflow DelaneKay/project-4-secure-software-supply-chain/.github/workflows/lab4-image-attestations.yml \
  --source-ref refs/heads/master --predicate-type https://slsa.dev/provenance/v1
```

### Verify the CycloneDX attestation

```bash
sbom_type=$(jq -er '.[0].verificationResult.statement.predicateType' sbom-verification.json)
gh attestation verify image-manifest.json \
  --repo DelaneKay/project-4-secure-software-supply-chain \
  --signer-workflow DelaneKay/project-4-secure-software-supply-chain/.github/workflows/lab4-image-attestations.yml \
  --source-ref refs/heads/master --predicate-type "$sbom_type"
```

The workflow derives the SBOM predicate type from its generated bundle and checks that it identifies CycloneDX before verifying. It preserves the image manifest, SBOM and both verification outputs. The SHA-256 identifies the raw OCI manifest rather than the exported tar archive. The verified provenance and SBOM belong to the attestation build. A registry digest and ECS deployment record would add the separate release evidence.

<details>
<summary>.github/workflows/lab4-image-attestations.yml</summary>

```yaml
name: Lab 4 image attestations

on:
  workflow_dispatch:

permissions:
  contents: read

jobs:
  attest:
    if: github.ref == 'refs/heads/master'
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    env:
      GH_TOKEN: ${{ github.token }}
    steps:
      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6
        with:
          persist-credentials: false

      - name: Build and export one OCI image
        id: image
        shell: bash
        run: |
          docker buildx create --name lab4-attest --driver docker-container
          docker buildx build --builder lab4-attest --platform linux/amd64 \
            --provenance=false --sbom=false \
            --output type=oci,dest=juice-shop.oci.tar juice-shop
          mkdir oci
          tar -xf juice-shop.oci.tar -C oci
          digest=$(jq -er '.manifests | select(length == 1) | .[0] | select(.mediaType == "application/vnd.oci.image.manifest.v1+json") | .digest' oci/index.json)
          [[ "$digest" =~ ^sha256:[a-f0-9]{64}$ ]]
          cp "oci/blobs/sha256/${digest#sha256:}" image-manifest.json
          printf '%s  image-manifest.json\n' "${digest#sha256:}" | sha256sum --check
          echo "digest=$digest" >> "$GITHUB_OUTPUT"

      - name: Extract the embedded CycloneDX SBOM
        shell: bash
        run: |
          # Walk layers from newest to oldest to locate the SBOM in the OCI image.
          jq -er '.layers | reverse | .[].digest' image-manifest.json > layer-digests.txt
          while IFS= read -r layer; do
            [[ "$layer" =~ ^sha256:[a-f0-9]{64}$ ]]
            if tar -xOf "oci/blobs/sha256/${layer#sha256:}" juice-shop/bom.json > juice-shop-sbom.json 2>/dev/null; then
              break
            fi
          done < layer-digests.txt
          jq -e '.bomFormat == "CycloneDX" and (.components | length > 0)' juice-shop-sbom.json

      - name: Sign build provenance
        uses: actions/attest@1e69f48acb82d1966a394da916b4c1698aa569d6 # v4
        with:
          subject-name: juice-shop-lab4
          subject-digest: ${{ steps.image.outputs.digest }}

      - name: Sign the CycloneDX SBOM
        id: sbom
        uses: actions/attest@1e69f48acb82d1966a394da916b4c1698aa569d6 # v4
        with:
          subject-name: juice-shop-lab4
          subject-digest: ${{ steps.image.outputs.digest }}
          sbom-path: juice-shop-sbom.json

      - name: Verify both attestations for the image manifest
        shell: bash
        env:
          SBOM_BUNDLE: ${{ steps.sbom.outputs.bundle-path }}
        run: |
          sbom_type=$(jq -er '.dsseEnvelope.payload | @base64d | fromjson | .predicateType | select(test("cyclonedx"; "i"))' "$SBOM_BUNDLE")
          signer="$GITHUB_REPOSITORY/.github/workflows/lab4-image-attestations.yml"
          gh attestation verify image-manifest.json --repo "$GITHUB_REPOSITORY" \
            --signer-workflow "$signer" --source-ref refs/heads/master \
            --predicate-type https://slsa.dev/provenance/v1 --format json > provenance-verification.json
          gh attestation verify image-manifest.json --repo "$GITHUB_REPOSITORY" \
            --signer-workflow "$signer" --source-ref refs/heads/master \
            --predicate-type "$sbom_type" --format json > sbom-verification.json

      - name: Upload attestation evidence
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7
        with:
          name: image-attestation-evidence
          path: |
            image-manifest.json
            juice-shop-sbom.json
            provenance-verification.json
            sbom-verification.json
          if-no-files-found: error
          retention-days: 14
```

</details>

<a id="troubleshooting"></a>

## 14. Challenges and diagnostic decisions

| Symptom | Diagnosis and correction | Evidence |
| --- | --- | --- |
| Lockfiles absent from Git status | npm disabled lockfiles and Git ignored both paths. I enabled generation and removed the ignore entries. | Both tracked lockfiles and [PR #5](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/5). |
| Git author identity unknown | I set the repository commit identity before retrying. | The lockfile commit appeared on the branch after the retry. |
| Terraform provider registry timeout | A validation message alone did not establish successful initialization. I checked the initializer and retried before relying on the plan. | Provider lockfile and saved plan. |
| AWS credentials could not be loaded | The job lacked the configured role ARN input. I set the environment variable consumed by the workflow and reran the identity check. | STS returned the expected assumed role. |
| No publisher Terraform output after apply | The saved plan was prepared from master before the Terraform file merged. I pulled the merge, checked the tracked file, and created a fresh plan. | Plan contained the expected role and inline policy. |
| HTTP 000 just after docker run | The process was still starting. I inspected logs, waited for it to bind, and repeated the read-only smoke test. | HTTP 200 and a running loopback-bound container. |
| npm E404 or ETIMEDOUT despite intermittent curl success | I separated DNS and HTTPS symptoms from npm metadata resolution. Native PowerShell DNS checks and WSL curl helped compare the paths. A fresh cache and a longer Node connection attempt made the exact-version lookup succeed. | npm returned 7.5.24 and the targeted lockfile update passed a dry run. |
| Scan comparison showed more findings after a change | The compared PRs used different base images. I compared both with the same 49-finding baseline and inspected advisory IDs. | Integration scan showed 44 findings. |
| Trivy step red while the report appeared | Exit code 1 enforced the gate after JSON was written. The report upload ran with always(). | Both report artifacts and the skipped publish job. |
| WSL dispatch timed out during the TLS handshake | The CLI request failed before a run appeared. I used the GitHub Actions manual dispatch path on master to complete the lab. | Run 50662775683 completed successfully. |

<a id="evidence-and-completion"></a>

## 15. Evidence and completion

| Evidence | Result |
| --- | --- |
| [Dependency lockfiles](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/5) | Root and frontend locks tracked. |
| [Base image refresh](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/23) and [tar update](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/24) | Independent changes with separate scan baselines. |
| [Integration scan](https://github.com/DelaneKay/project-4-secure-software-supply-chain/actions/runs/50640970771) | 44 findings, including 39 High and 5 Critical. |
| [SBOM publishing](https://github.com/DelaneKay/project-4-secure-software-supply-chain/actions/runs/50643815079) | CycloneDX inventory and Trivy report retained in one run. |
| [Publisher IAM role](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/27) and [identity workflow](https://github.com/DelaneKay/project-4-secure-software-supply-chain/pull/28) | OIDC session verified. IAM simulation showed repository-specific allow and deny decisions. |
| [Release-gate run](https://github.com/DelaneKay/project-4-secure-software-supply-chain/actions/runs/50656917049) | Failed Trivy step, skipped publish job, SBOM and vulnerability report retained. |
| [Attestation run](https://github.com/DelaneKay/project-4-secure-software-supply-chain/actions/runs/50662775683) | Signed build provenance and CycloneDX SBOM both verified against one OCI manifest. |
| [Attestation evidence archive](https://github.com/DelaneKay/project-4-secure-software-supply-chain/actions/runs/50662775683/artifacts/17381575109) | Manifest, SBOM, and both verification outputs. Artifact links follow the retention policy. |

The original AWS target included a successful gated ECR push, verification against the published registry digest, and ECS Fargate deployment by that digest. Those milestones remain open. The attestation job used its own build. I did not verify that it shares the gated scan's image digest. Branch protection, Dependabot and full dependency and application test coverage remain unverified against the original checklist. The evidence supports the demonstrated controls without a formal SLSA Build L2 claim.

[Portfolio case study](https://delanekay.github.io/project-4/) · [Repository workflows](https://github.com/DelaneKay/project-4-secure-software-supply-chain/actions)
