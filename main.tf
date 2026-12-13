# Amazon ECR — private container image registry (Terraform)
#
# Provisions: a KMS key, a private ECR repository with tag immutability and
# scan-on-push, a lifecycle policy (expire untagged images after 7 days,
# keep the last 10 tagged images), cross-region replication, and the IAM
# role ECS tasks use to pull images.
#
# Cost warning: storage is $0.10 per GB-month and grows with every push —
# the lifecycle policy below is what keeps the bill flat. Pulls from inside
# AWS (same region, to ECS/EC2) are free; pulls over the internet are not.
# `terraform destroy` when you are done experimenting.
#
# Usage:
#   terraform init
#   terraform apply
#   aws ecr get-login-password --region ap-southeast-1 \
#     | docker login --username AWS --password-stdin \
#       <account-id>.dkr.ecr.ap-southeast-1.amazonaws.com

terraform {
  required_version = ">= 1.9"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ---------------------------------------------------------------------------
# Variables
# ---------------------------------------------------------------------------

variable "aws_region" {
  description = "AWS region for the ECR repository."
  type        = string
  default     = "ap-southeast-1" # Singapore — closest to Indonesia
}

variable "project" {
  description = "Name prefix for every resource (also the repository name)."
  type        = string
  default     = "my-api"
}

variable "replica_region" {
  description = "Second region images are replicated to. Set to \"\" to skip replication."
  type        = string
  default     = "ap-southeast-2" # Sydney — the nearest second region
}

variable "keep_tagged_images" {
  description = "How many recent tagged images the lifecycle policy keeps."
  type        = number
  default     = 10
}

# ---------------------------------------------------------------------------
# KMS — customer-managed key for image encryption at rest
# ---------------------------------------------------------------------------

resource "aws_kms_key" "ecr" {
  description             = "Encryption key for the ${var.project} ECR repository."
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = {
    Name    = "${var.project}-ecr-kms"
    Project = var.project
  }
}

# ---------------------------------------------------------------------------
# ECR — private repository
# ---------------------------------------------------------------------------

resource "aws_ecr_repository" "app" {
  name                 = var.project
  image_tag_mutability = "IMMUTABLE" # a pushed tag can never be overwritten

  # Scan every image for vulnerabilities the moment it is pushed.
  # (Enhanced/continuous scanning via Inspector is enabled separately:
  #  aws_ecr_registry_scanning_configuration, see the README.)
  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.ecr.arn
  }

  tags = {
    Name        = var.project
    Project     = var.project
    Environment = "demo"
  }
}

# ---------------------------------------------------------------------------
# Lifecycle policy — the depot manager: expire untagged images after 7 days,
# keep only the last N tagged images. Without this, storage grows forever.
# ---------------------------------------------------------------------------

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep only the last ${var.keep_tagged_images} tagged images"
        selection = {
          tagStatus        = "tagged"
          tagPrefixList    = ["v"]
          countType        = "imageCountMoreThan"
          countNumber      = var.keep_tagged_images
        }
        action = { type = "expire" }
      },
    ]
  })
}

# ---------------------------------------------------------------------------
# Cross-region replication — every push is copied to the replica region,
# so deploys there pull locally instead of across the world.
# ---------------------------------------------------------------------------

resource "aws_ecr_replication_configuration" "app" {
  count = var.replica_region == "" ? 0 : 1

  replication_configuration {
    rule {
      destination {
        region      = var.replica_region
        registry_id = data.aws_caller_identity.current.account_id
      }
    }
  }
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# IAM — role ECS tasks assume to pull images from this repository.
# Attach this role as the task *execution* role in your task definition.
# Least privilege: pull from this repository only, nothing else.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ecs_task_execution_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ecs_task_execution" {
  name               = "${var.project}-ecs-task-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_execution_assume_role.json

  tags = {
    Project = var.project
  }
}

# AWS-managed policy: the standard execution-role permissions (logs, ECR auth).
resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Narrow pull access to this repository (the managed policy above grants
# GetAuthorizationToken broadly; this adds the per-repository pull rights).
resource "aws_iam_role_policy" "ecs_task_execution_ecr_pull" {
  name = "${var.project}-ecr-pull"
  role = aws_iam_role.ecs_task_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
        ]
        Resource = [aws_ecr_repository.app.arn]
      },
    ]
  })
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------

output "repository_url" {
  description = "Full registry URI — tag images with this, e.g. <url>:v1.0.0"
  value       = aws_ecr_repository.app.repository_url
}

output "repository_arn" {
  description = "ARN of the ECR repository."
  value       = aws_ecr_repository.app.arn
}

output "ecs_task_execution_role_arn" {
  description = "IAM role ARN to use as the ECS task execution role."
  value       = aws_iam_role.ecs_task_execution.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS key encrypting images at rest."
  value       = aws_kms_key.ecr.arn
}
