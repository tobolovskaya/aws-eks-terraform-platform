# Security regression tests.
#
# These tests run `terraform plan` against mocked providers, so they need
# no AWS account and cost nothing. They check that the hardening done in
# earlier pull requests stays in place: if someone flips a secure default,
# CI fails.
#
# Run locally: terraform init -backend=false && terraform test

mock_provider "aws" {
  # Mocked values are random strings by default; give the data sources
  # realistic values where the provider validates the format (policy JSON).
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRole\",\"Principal\":{\"Service\":\"vpc-flow-logs.amazonaws.com\"}}]}"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_region" {
    defaults = {
      name = "eu-north-1"
    }
  }

  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-north-1a", "eu-north-1b"]
    }
  }
}

mock_provider "kubernetes" {}

# Helm releases (Jenkins, Argo CD) are planned against a mock, never a cluster
mock_provider "helm" {}

mock_provider "tls" {
  mock_data "tls_certificate" {
    defaults = {
      certificates = [{ sha1_fingerprint = "0000000000000000000000000000000000000000" }]
    }
  }
}

variables {
  tags = {
    Project     = "test"
    Environment = "test"
  }
}

run "vpc_is_locked_down" {
  command = plan

  module {
    source = "./modules/vpc"
  }

  variables {
    vpc_cidr             = "10.0.0.0/16"
    availability_zones   = ["eu-north-1a", "eu-north-1b"]
    public_subnet_cidrs  = ["10.0.1.0/24", "10.0.2.0/24"]
    private_subnet_cidrs = ["10.0.11.0/24", "10.0.12.0/24"]
  }

  assert {
    condition     = aws_flow_log.main[0].traffic_type == "ALL"
    error_message = "VPC flow logs must capture all traffic."
  }

  assert {
    condition     = aws_cloudwatch_log_group.flow_logs[0].retention_in_days == 365
    error_message = "Flow logs must be kept for 365 days."
  }
}

run "eks_api_is_private_and_secrets_encrypted" {
  command = plan

  module {
    source = "./modules/eks"
  }

  variables {
    cluster_name    = "test-cluster"
    vpc_id          = "vpc-12345678"
    subnet_ids      = ["subnet-11111111", "subnet-22222222"]
    node_subnet_ids = ["subnet-11111111", "subnet-22222222"]
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_public_access == false
    error_message = "The Kubernetes API endpoint must not be public."
  }

  assert {
    condition     = contains(aws_eks_cluster.main.encryption_config[0].resources, "secrets")
    error_message = "Kubernetes secrets must be encrypted with KMS."
  }

  assert {
    condition     = aws_launch_template.node_group[0].metadata_options[0].http_tokens == "required"
    error_message = "Nodes must require IMDSv2."
  }

  assert {
    condition     = aws_launch_template.node_group[0].metadata_options[0].http_put_response_hop_limit == 1
    error_message = "IMDS hop limit must be 1 so pods cannot reach node credentials."
  }
}

run "rds_password_is_managed_by_aws" {
  command = plan

  module {
    source = "./modules/rds"
  }

  variables {
    vpc_id     = "vpc-12345678"
    subnet_ids = ["subnet-11111111", "subnet-22222222"]
  }

  assert {
    condition     = aws_db_instance.main[0].manage_master_user_password == true
    error_message = "The master password must be managed by Secrets Manager."
  }

  assert {
    condition     = aws_db_instance.main[0].storage_encrypted == true
    error_message = "Database storage must be encrypted."
  }

  assert {
    condition     = aws_db_instance.main[0].publicly_accessible == false
    error_message = "The database must not be reachable from the internet."
  }
}

run "ecr_tags_are_immutable_and_encrypted" {
  command = plan

  module {
    source = "./modules/ecr"
  }

  variables {
    repository_name = "test-app"
  }

  assert {
    condition     = aws_ecr_repository.main.image_tag_mutability == "IMMUTABLE"
    error_message = "Image tags must be immutable."
  }

  assert {
    condition     = aws_ecr_repository.main.encryption_configuration[0].encryption_type == "KMS"
    error_message = "Images must be encrypted with KMS."
  }
}

# Jenkins and Argo CD admin UIs (synthetic values, mocked providers):
# ClusterIP by default; an optional LoadBalancer is internal and needs
# explicit, narrow source CIDRs. Wide ranges are rejected in every notation.

run "argocd_is_cluster_ip_by_default" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password = "synthetic-test-password"
  }

  assert {
    condition     = length(kubernetes_service.argocd_lb) == 0
    error_message = "Argo CD must not get a LoadBalancer unless it is turned on."
  }
}

run "argocd_load_balancer_requires_source_ranges" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
  }

  expect_failures = [kubernetes_service.argocd_lb]
}

run "argocd_rejects_ipv4_any" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["0.0.0.0/0"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_rejects_ipv4_half" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["0.0.0.0/1", "128.0.0.0/1"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_rejects_ipv4_wide" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["10.0.0.0/8"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_rejects_ipv6_any" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["::/0"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_rejects_ipv4_mapped" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["::ffff:0.0.0.0/96"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_rejects_short_form" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["0/0"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_rejects_no_prefix" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["203.0.113.10"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "argocd_load_balancer_accepts_narrow_cidrs_and_is_internal" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["203.0.113.10/32", "198.51.100.0/24", "2001:db8::/48"]
  }

  assert {
    condition     = length(kubernetes_service.argocd_lb[0].spec[0].load_balancer_source_ranges) == 3
    error_message = "The listed CIDR blocks must be kept."
  }

  assert {
    condition     = kubernetes_service.argocd_lb[0].metadata[0].annotations["service.beta.kubernetes.io/aws-load-balancer-scheme"] == "internal"
    error_message = "The Argo CD LoadBalancer must be internal by default."
  }

  assert {
    condition     = kubernetes_service.argocd_lb[0].metadata[0].annotations["service.beta.kubernetes.io/aws-load-balancer-internal"] == "true"
    error_message = "The Argo CD LoadBalancer must be internal by default."
  }
}

run "argocd_internet_facing_only_when_explicit" {
  command = plan

  module {
    source = "./modules/argo_cd"
  }

  variables {
    admin_password               = "synthetic-test-password"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["203.0.113.10/32"]
    load_balancer_internal       = false
  }

  assert {
    condition     = kubernetes_service.argocd_lb[0].metadata[0].annotations["service.beta.kubernetes.io/aws-load-balancer-scheme"] == "internet-facing"
    error_message = "With load_balancer_internal = false the scheme must stay internet-facing, as set explicitly."
  }

  assert {
    condition     = !contains(keys(kubernetes_service.argocd_lb[0].metadata[0].annotations), "service.beta.kubernetes.io/aws-load-balancer-internal")
    error_message = "With load_balancer_internal = false the internal annotation must not be set."
  }
}

run "jenkins_is_cluster_ip_by_default" {
  command = plan

  module {
    source = "./modules/jenkins"
  }

  variables {
    admin_password     = "synthetic-test-password"
    oidc_provider_arn  = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    oidc_provider_url  = "oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    ecr_repository_arn = "arn:aws:ecr:eu-north-1:123456789012:repository/test-app"
  }

  assert {
    condition     = length(kubernetes_service.jenkins_lb) == 0
    error_message = "Jenkins must not get a LoadBalancer unless it is turned on."
  }
}

run "jenkins_load_balancer_requires_source_ranges" {
  command = plan

  module {
    source = "./modules/jenkins"
  }

  variables {
    admin_password               = "synthetic-test-password"
    oidc_provider_arn            = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    oidc_provider_url            = "oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    ecr_repository_arn           = "arn:aws:ecr:eu-north-1:123456789012:repository/test-app"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
  }

  expect_failures = [kubernetes_service.jenkins_lb]
}

run "jenkins_rejects_open_internet" {
  command = plan

  module {
    source = "./modules/jenkins"
  }

  variables {
    admin_password               = "synthetic-test-password"
    oidc_provider_arn            = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    oidc_provider_url            = "oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    ecr_repository_arn           = "arn:aws:ecr:eu-north-1:123456789012:repository/test-app"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["0.0.0.0/0"]
  }

  expect_failures = [var.load_balancer_source_ranges]
}

run "jenkins_load_balancer_is_internal_with_narrow_cidr" {
  command = plan

  module {
    source = "./modules/jenkins"
  }

  variables {
    admin_password               = "synthetic-test-password"
    oidc_provider_arn            = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    oidc_provider_url            = "oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLE"
    ecr_repository_arn           = "arn:aws:ecr:eu-north-1:123456789012:repository/test-app"
    service_type                 = "LoadBalancer"
    create_load_balancer_service = true
    load_balancer_source_ranges  = ["203.0.113.10/32"]
  }

  assert {
    condition     = kubernetes_service.jenkins_lb[0].metadata[0].annotations["service.beta.kubernetes.io/aws-load-balancer-scheme"] == "internal"
    error_message = "The Jenkins LoadBalancer must be internal by default."
  }
}

# Worker nodes: private subnets by default, no public IP, fail closed
# (synthetic subnet IDs, mocked providers)
run "eks_nodes_use_private_subnets_by_default" {
  command = plan

  module {
    source = "./modules/eks"
  }

  variables {
    cluster_name    = "test-cluster"
    vpc_id          = "vpc-12345678"
    subnet_ids      = ["subnet-private1", "subnet-private2", "subnet-public1", "subnet-public2"]
    node_subnet_ids = ["subnet-private1", "subnet-private2"]
  }

  assert {
    condition     = toset(aws_eks_node_group.main[0].subnet_ids) == toset(["subnet-private1", "subnet-private2"])
    error_message = "Node groups without their own subnets must use the private node subnets, not the cluster subnets."
  }

  assert {
    condition     = tostring(aws_launch_template.node_group[0].network_interfaces[0].associate_public_ip_address) == "false"
    error_message = "The node launch template must never assign a public IP."
  }

  assert {
    condition     = length(aws_launch_template.node_group[0].network_interfaces[0].security_groups) == 1
    error_message = "Nodes must keep the node security group."
  }
}

run "eks_nodes_fail_closed_without_private_subnets" {
  command = plan

  module {
    source = "./modules/eks"
  }

  variables {
    cluster_name = "test-cluster"
    vpc_id       = "vpc-12345678"
    subnet_ids   = ["subnet-private1", "subnet-private2", "subnet-public1", "subnet-public2"]
  }

  expect_failures = [aws_eks_node_group.main]
}

run "eks_node_group_explicit_subnets_override" {
  command = plan

  module {
    source = "./modules/eks"
  }

  variables {
    cluster_name    = "test-cluster"
    vpc_id          = "vpc-12345678"
    subnet_ids      = ["subnet-private1", "subnet-private2", "subnet-public1", "subnet-public2"]
    node_subnet_ids = ["subnet-private1", "subnet-private2"]
    node_groups = [
      {
        name                       = "custom"
        instance_types             = ["t3.medium"]
        ami_type                   = "AL2023_x86_64_STANDARD"
        capacity_type              = "ON_DEMAND"
        desired_size               = 1
        max_size                   = 2
        min_size                   = 1
        max_unavailable_percentage = 25
        disk_size                  = 50
        disk_type                  = "gp3"
        subnet_ids                 = ["subnet-private3"]
        labels                     = {}
        taints                     = []
      }
    ]
  }

  assert {
    condition     = toset(aws_eks_node_group.main[0].subnet_ids) == toset(["subnet-private3"])
    error_message = "A node group's own subnet_ids must take precedence."
  }
}
