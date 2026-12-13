# Amazon ECR Container Registry Guide

![AWS](https://img.shields.io/badge/AWS-ECR-FF9900?style=flat-square)
![Containers](https://img.shields.io/badge/Containers-Docker%20%7C%20OCI-2496ED?style=flat-square)
![Terraform](https://img.shields.io/badge/Terraform-1.9%2B-7B42BC?style=flat-square)
![Docker](https://img.shields.io/badge/Docker-Images%20%7C%20Helm%20OCI-2496ED?style=flat-square)
![License](https://img.shields.io/badge/license-MIT-lightgrey?style=flat-square)

> A complete container image registry on AWS — store, scan, and ship Docker images to ECS, EKS, and Lambda without running a registry yourself.

## TL;DR

A Docker image is your whole application sealed in a box: the code, the libraries, the runtime, the config — everything it needs to run, frozen at one exact version. The problem is where to keep those boxes. Your laptop is not a warehouse, and a public Docker Hub account is a shared shelf anyone can bump into. **Amazon Elastic Container Registry (ECR)** is a private, managed warehouse for those boxes: you push an image once, ECR stores it encrypted, scans it for known vulnerabilities, and hands it to ECS, EKS, or Lambda whenever a task starts — anywhere in your AWS account, in any region you replicate to.

Think of it like a shipping-container depot. A container image is a sealed shipping container: everything inside is packed, labelled, and identical no matter which port it arrives at. ECR is the guarded depot where the containers are stacked. The **repository** is one numbered bay in the depot (one per application); a **tag** is the label stuck on a container (`v1.2.3`, `latest`); **image scanning** is the customs inspection that X-rays each container for hidden problems before it is allowed on a truck; and **lifecycle policies** are the depot manager who throws away old, unlabelled containers so the yard never fills up with junk.

```mermaid
flowchart LR
    Dev["Developer<br/>docker build"] --> CI["CI/CD<br/>CodeBuild · GitHub Actions"]
    CI --> Push["docker push<br/>(IAM auth, 12h token)"]
    Push --> ECR["ECR Private Repository<br/>encrypted · scanned · replicated"]
    ECR --> ECS["ECS Fargate<br/>tasks pull image"]
    ECR --> EKS["EKS<br/>pods pull image"]
    ECR --> LAM["Lambda<br/>container image"]
    ECR --> PUB["ECR Public<br/>public.ecr.aws"]
```

**Contents:** [What ECR is](#what-is-amazon-ecr) · [Architecture](#architecture) · [How each piece works](#how-each-piece-works) · [ECR vs the alternatives](#ecr-vs-the-alternatives) · [Quick start](#quick-start) · [Cost control](#cost-control) · [Best practices](#best-practices) · [Troubleshooting](#troubleshooting)

## What Is Amazon ECR?

**Amazon Elastic Container Registry (ECR)** is a fully managed Docker container image registry. A **container registry** is a storage service for container images — the place your CI pipeline pushes images to, and the place your compute services pull images from. "Fully managed" means AWS runs the storage, the replication, the encryption, and the scaling; you work at the level of repositories and tags.

Three words explain almost everything about ECR: **private**, **scanned**, and **integrated**.

- **Private by default.** A private repository is only visible inside your AWS account (or the accounts you explicitly share it with). There is no public URL to guess, and no anonymous pull. ECR Public is a separate, opt-in service for images you deliberately want the world to pull.
- **Scanned on arrival.** Every image can be scanned for known vulnerabilities (CVEs) the moment it is pushed, and continuously afterwards with enhanced scanning. A bad base image gets flagged *before* it runs in production, not after an incident.
- **Integrated with everything that runs containers.** ECS, EKS, Lambda, CodeBuild, and App Runner all pull from ECR natively with IAM authentication — no long-lived Docker Hub password stored in a secret somewhere.

The everyday analogy: a photo library versus a shoebox of prints. A registry is the photo library — every photo labelled, dated, and searchable, with duplicates pruned automatically. Pushing images to random places (a laptop, a shared drive, an unsecured server) is the shoebox: it works until the one print you need is missing, mislabelled, or three versions out of date.

### Images, repositories, and tags — the three nouns

| Concept | What it is | Analogy |
|---|---|---|
| **Image** | A frozen snapshot of an app: code + runtime + libraries + config, identified by a digest (SHA-256) | One sealed shipping container |
| **Repository** | A named collection of images for one application, e.g. `my-api` | One numbered bay in the depot |
| **Tag** | A human-readable label on one image, e.g. `v1.2.3` or `latest` | The sticker on the container |

The digest is the truth; the tag is a nickname. Two tags can point at the same digest, and a tag can be moved to a new digest — which is exactly why production should pin digests, not `latest`. `latest` is a moving target: it means "whatever was pushed most recently", and that is a promise nobody can keep.

## Architecture

![Amazon ECR container registry reference architecture](architecture.svg)

How the pieces fit:

1. **Developers and CI/CD** build images (`docker build`) and push them to ECR. Authentication is an IAM-backed token that lasts 12 hours — `aws ecr get-login-password | docker login` — so there is no static registry password to leak.
2. **ECR Private Repository** stores the images encrypted (AES-256 by default, or a customer-managed KMS key). **Image scanning** runs on push, and **enhanced scanning** (Amazon Inspector) keeps watching for new CVEs after the image is stored.
3. **Lifecycle policies** automatically expire old images — untagged images after 7 days, and all but the last 10 tagged images — so the registry never becomes an attic of forgotten layers.
4. **ECS Fargate tasks and EKS pods** in private subnets pull images through **VPC endpoints** (`ecr.api`, `ecr.dkr`, plus the S3 gateway endpoint for image layers), so image traffic never crosses the public internet.
5. **Cross-region replication** copies images to a second region automatically, so a deployment in another region pulls from a nearby registry instead of across the world.
6. **CloudTrail** records every API call (who pushed what, when); **CloudWatch** collects pull/push metrics and alarms.

## How Each Piece Works

### 1. Repositories and tags — the depot and the labels

A repository holds all the versions of one application. You create one per service (`payments-api`, `web-frontend`), not one per environment — environments are tags or digests on the same repository (`payments-api:staging-abc123`, `payments-api:v1.2.3`).

Analogy: a filing cabinet. The repository is one drawer labelled "payments-api". Each image is a folder in that drawer. The tag is the tab on the folder. You would never create a separate drawer for "payments-api in staging" — you just put the staging folder in the same drawer and label it clearly.

- **Tag immutability.** Turn this on and a tag can never be overwritten. Push `v1.2.3` once, and nobody — not even you, not even a buggy CI job — can push a *different* image under the same tag. This is the single most important setting for reproducible deploys: the tag you tested is the tag you ship.
- **Image tags vs digests.** A tag is a nickname; a digest (`sha256:9f86...`) is the fingerprint of the exact bytes. Pin digests in production task definitions and Kubernetes manifests. Tags are for humans; digests are for machines that must not be surprised.
- **Helm charts and OCI artifacts.** ECR stores any OCI artifact, not just container images — including Helm charts. One registry for images *and* charts keeps the deploy story in one place.

```bash
# The daily loop: build, tag, push
docker build -t payments-api:v1.2.3 .
aws ecr get-login-password --region ap-southeast-1 \
  | docker login --username AWS --password-stdin \
    123456789012.dkr.ecr.ap-southeast-1.amazonaws.com

docker tag payments-api:v1.2.3 \
  123456789012.dkr.ecr.ap-southeast-1.amazonaws.com/payments-api:v1.2.3
docker push 123456789012.dkr.ecr.ap-southeast-1.amazonaws.com/payments-api:v1.2.3
```

### 2. Image scanning — customs inspection for containers

Every image is built from layers, and layers come from base images, which contain an operating system and dozens of libraries. Any of those can carry a known vulnerability (CVE). Scanning checks every layer against a vulnerability database and reports what it finds.

Analogy: airport security for luggage. Basic scanning is the X-ray at check-in: it looks at the bag once, when it arrives. Enhanced scanning is a security team that keeps re-checking bags already in the hold whenever a new threat is announced — because a bag that was clean last week can become a problem when a new CVE is published today.

- **Basic scanning (on push or manual).** Free-ish, built in, scans the OS packages in the image. Good enough for a first line of defence.
- **Enhanced scanning (Amazon Inspector).** Continuous scanning that also covers language packages (Python, Node.js, Java, …), scores findings by severity, and keeps re-scanning as new CVEs appear. Turn it on for anything that faces the internet or handles sensitive data.
- **Scan findings as a gate.** The useful pattern is not "scan and look at the report sometimes" — it is "CI fails the build if a CRITICAL finding exists". The scan result should block the deploy, not decorate a dashboard nobody opens.

### 3. Lifecycle policies — the depot manager who throws things away

Every push adds layers, and layers cost storage. Without cleanup, a busy CI pipeline creates hundreds of images a week and the bill grows quietly. A **lifecycle policy** is a JSON rule that expires images automatically.

Analogy: a fridge with an expiry-date rule. Untagged images are leftovers with no label — throw them away after 7 days. Tagged images are meals you named — keep the last 10, throw away the older ones. Nobody has to remember to clean the fridge; the rule does it every night.

```json
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Expire untagged images after 7 days",
      "selection": {
        "tagStatus": "untagged",
        "countType": "sinceImagePushed",
        "countUnit": "days",
        "countNumber": 7
      },
      "action": { "type": "expire" }
    },
    {
      "rulePriority": 2,
      "description": "Keep only the last 10 tagged images",
      "selection": {
        "tagStatus": "tagged",
        "tagPrefixList": ["v"],
        "countType": "imageCountMoreThan",
        "countNumber": 10
      },
      "action": { "type": "expire" }
    }
  ]
}
```

One warning: lifecycle policies delete *images*, not *tags you still need*. Never write a rule that expires images matching a tag pattern your production task definition still points at. Pin production to digests, and keep the images those digests reference.

### 4. Replication and pull-through cache — copies where you need them

- **Cross-region replication** copies every pushed image to one or more other regions automatically. A team deploying in Singapore and Virginia pushes once in Singapore and pulls locally in Virginia — no manual `docker pull` + `docker push` dance, no cross-region transfer on every deploy.
- **Cross-account replication** does the same across accounts: a central "golden image" account builds hardened base images, and every workload account receives them automatically. This is how platform teams distribute a single approved base image to the whole company.
- **Pull-through cache** lets ECR act as a mirror for public registries (Docker Hub, Quay, GitHub Container Registry, …). Your cluster pulls `docker.io/library/nginx` through ECR instead of directly from Docker Hub — which means Docker Hub's anonymous rate limits stop being your problem, and every pull is cached, logged, and inside your VPC.

### 5. Authentication and access — who may push, who may pull

ECR has no passwords of its own. Access is pure IAM:

- **Push** requires `ecr:PutImage`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, and friends — grant them to the CI/CD role, never to a human's long-lived key.
- **Pull** requires `ecr:BatchGetImage` and `ecr:GetDownloadUrlForLayer` — grant them to the ECS task execution role or the EKS node role.
- **Cross-account pull** is a **repository policy**: a JSON policy on the repository itself that names the other account's role. The other account pulls with its own IAM identity; no credential is ever shared.
- **The login token** (`aws ecr get-login-password`) is valid for 12 hours and is scoped to your IAM identity. If it leaks, it dies on its own — which is the whole point of short-lived tokens.

The most common beginner mistake is putting a static Docker Hub password into CI secrets and forgetting it exists. IAM-based auth removes the secret entirely: the CI job's role *is* the credential, and it expires when the job ends.

### 6. Encryption and VPC endpoints — keeping the images private

- **Encryption at rest:** AES-256 by default; switch to a customer-managed **KMS key** when you need key rotation, audit, or control over who can decrypt. The KMS key policy decides who can read images at all.
- **VPC endpoints:** ECS tasks and EKS nodes in private subnets reach ECR through interface endpoints (`ecr.api`, `ecr.dkr`) and the S3 gateway endpoint (image layers are stored in S3 behind the scenes). Without them, a private subnet cannot pull images at all — the task fails with a cryptic "cannot pull image" error that is really a networking error.
- **ECR Public** is the exception: public repositories live at `public.ecr.aws` and are meant for the world. Never put a private image there by accident — the namespace is global and the name you pick is visible to everyone.

## ECR vs the Alternatives

| | ECR | Docker Hub | Harbor (self-hosted) | Google Artifact Registry | Azure Container Registry |
|---|---|---|---|---|---|
| **Hosted by** | AWS (managed) | Docker Inc. | You (on your own cluster) | Google Cloud | Microsoft Azure |
| **Private repos** | Yes, IAM-controlled | Paid plan for private | Yes | Yes | Yes |
| **Vulnerability scanning** | Basic + Inspector (continuous) | Docker Scout (paid tiers) | Trivy (built in) | Built in | Microsoft Defender |
| **IAM integration** | Native (no passwords) | Tokens / PATs | OIDC / LDAP | Google IAM | Azure AD |
| **Works best with** | ECS, EKS, Lambda on AWS | Anywhere, Docker-native | Air-gapped / on-prem | GKE, Cloud Run | AKS, Azure Container Apps |
| **You manage** | Almost nothing | Nothing | The whole registry | Almost nothing | Almost nothing |
| **Use it when** | Your workloads run on AWS | You need public images or Docker-native features | Compliance demands on-prem | Your workloads run on GCP | Your workloads run on Azure |

Rule of thumb: use the registry that lives next to your compute. Images are pulled on every deploy and every scale-out — pulling across clouds on every task start is slow, expensive, and fragile. ECR for AWS workloads, Artifact Registry for GCP, ACR for Azure, Docker Hub for public distribution.

## Quick Start

`main.tf` in this repo provisions a production-shaped private repository: KMS encryption, scan-on-push, tag immutability, a lifecycle policy (expire untagged after 7 days, keep last 10 tagged), cross-region replication, and the IAM role ECS tasks use to pull.

```bash
terraform init
terraform apply   # review the plan: ~8 resources, no surprises
```

Then push your first image and run it on Fargate:

```bash
# 1. Log in (token lasts 12 hours)
aws ecr get-login-password --region ap-southeast-1 \
  | docker login --username AWS --password-stdin \
    $(terraform output -raw repository_url | cut -d/ -f1)

# 2. Build, tag, push
docker build -t my-api:v1.0.0 .
docker tag my-api:v1.0.0 $(terraform output -raw repository_url):v1.0.0
docker push $(terraform output -raw repository_url):v1.0.0

# 3. Check the scan result before you deploy
aws ecr describe-image-scan-findings \
  --repository-name my-api --image-id imageTag=v1.0.0 \
  --query 'imageScanFindings.findingSeverityCounts'

# 4. Deploy: point your ECS task definition (or EKS manifest) at the
#    repository URI + digest, and let the task execution role pull it.
```

> **Clean up when done:** `terraform destroy`. Storage is cheap per GB, but a forgotten registry full of images keeps billing quietly — and the habit of destroying demo resources is what keeps the bill at zero. See [Cost control](#cost-control).

## Cost Control

ECR bills surprise people for three reasons, and all three are avoidable:

1. **Storage nobody prunes.** $0.10 per GB-month sounds tiny until CI pushes 500 MB images 20 times a day and nothing ever expires. Turn on a lifecycle policy on day one — untagged after 7 days, keep the last 10 tagged — and the storage line stays flat.
2. **Data transfer out to the internet.** Pulls from inside AWS (same region, to ECS/EC2) are free; pulls over the internet cost $0.09/GB after the first free GB. Cross-region replication also moves data — replicate only to regions you actually deploy in.
3. **Enhanced scanning left on everywhere.** Inspector enhanced scanning bills per image scanned (and re-scanned). It is worth it for production images; for a scratch repo full of throwaway CI builds, basic on-push scanning is enough.

Practical habits: tag everything (`Project`, `Owner`, `Environment`), set a **CloudWatch billing alarm** at a threshold you actually notice, check **AWS Cost Explorer** filtered by the `Amazon ECR` service once a week, and watch the `RepositoryPullCount` and storage metrics — a repository whose pull count is zero but whose storage keeps growing is a repo full of images nobody runs.

## Best Practices

- **Turn on tag immutability for production repositories.** The tag you tested must be the tag you ship — no overwriting, no surprises.
- **Pin digests in production, tags in development.** Task definitions and Kubernetes manifests should reference `image@sha256:…`; humans use tags, machines use fingerprints.
- **Scan on push, gate on findings.** Enable scanning on every repository, and fail the CI build on CRITICAL findings — a scan that nobody acts on is decoration.
- **Write a lifecycle policy on day one.** Untagged images expire after 7 days; keep the last 10 tagged images. Registries without a policy only ever grow.
- **Keep base images small and current.** `alpine` or distroless base images mean fewer packages, fewer CVEs, and faster pulls. Rebuild base images on a schedule — a base image from six months ago carries six months of published CVEs.
- **Pull through VPC endpoints in private subnets.** Tasks in private subnets need `ecr.api`, `ecr.dkr`, and the S3 gateway endpoint, or pulls fail with a misleading error.
- **One repository per service, not per environment.** Environments are tags on the same repository. Separate repos per environment multiply the policies, the scanning, and the confusion.
- **Use a central golden-image account for base images.** Build hardened base images once, replicate them to workload accounts, and let every team start from an image the platform team already scanned.
- **Never store secrets in image layers.** A secret baked into a layer is in the registry forever, even after you delete the tag — layers are content-addressed and shared. Use Secrets Manager or environment variables at runtime.
- **Monitor pull failures from day one.** `ecr:BatchGetImage` denials and pull timeouts are the first symptom of IAM and networking mistakes — check CloudTrail before adding more permissions.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `docker push` fails with `denied: requested access to the resource is denied` | IAM identity lacks push permissions, or the login token expired (12h) | Re-run `aws ecr get-login-password \| docker login`; check the CI role has `ecr:PutImage` and layer-upload permissions |
| ECS task fails with `CannotPullContainerError` | Task execution role lacks pull permissions, or no VPC endpoints in private subnets | Grant `ecr:BatchGetImage` + `ecr:GetDownloadUrlForLayer` to the execution role; add `ecr.api`, `ecr.dkr`, and S3 gateway endpoints |
| `no basic auth credentials` on pull | Docker is not logged in to ECR (or the token expired) | Log in again; in CI, run the login step in the same job as the push/pull |
| Image tag overwritten by a later push | Tag mutability is off and CI pushed the same tag twice | Enable `image_tag_mutability = "IMMUTABLE"`; push unique tags (git SHA) instead of reusing `latest` |
| Scan findings are empty / scan never finishes | Basic scanning only covers OS packages; enhanced scanning not enabled | Enable enhanced scanning (Inspector) for language-package findings; check `describe-image-scan-findings` status |
| Storage cost keeps growing | No lifecycle policy, or CI pushes a new image per commit | Add a lifecycle policy (expire untagged after 7 days, keep last 10 tagged); stop pushing an image for every commit that never deploys |
| Cross-region pull is slow | No replication to that region — pulls cross regions | Enable cross-region replication to every region you deploy in |
| `docker pull` from Docker Hub is rate-limited | Anonymous Docker Hub pulls are capped | Set up an ECR pull-through cache rule for Docker Hub and pull through ECR |
| `terraform apply` fails on the replication config | Destination region/registry not configured, or missing `ecr:CreateRepository` in the destination | Verify the destination region and that the replication role can create repositories there |
| Old image still runs after a new push | Task definition / manifest pins an old tag or digest | Update the task definition (new revision) or manifest to the new digest, then redeploy — ECR stores images, it does not deploy them |

## What This Repo Contains

| File | Purpose |
|---|---|
| `README.md` | This guide |
| `architecture.svg` | Reference architecture diagram (classic AWS style) |
| `main.tf` | Terraform: KMS key, ECR private repository (immutable tags, scan on push, lifecycle policy), cross-region replication, ECS task execution role |

## Further Reading

- [Amazon ECR User Guide](https://docs.aws.amazon.com/AmazonECR/latest/userguide/what-is-ecr.html)
- [ECR Image Scanning](https://docs.aws.amazon.com/AmazonECR/latest/userguide/image-scanning.html) — basic vs enhanced (Inspector) scanning
- [ECR Lifecycle Policies](https://docs.aws.amazon.com/AmazonECR/latest/userguide/LifecyclePolicies.html)
- [ECR Pricing](https://aws.amazon.com/ecr/pricing/) — check the per-GB storage and data-transfer rates for your region
- [AWS Certified Developer – Associate](https://aws.amazon.com/certification/certified-developer-associate/) — the cert this registry maps to most directly
