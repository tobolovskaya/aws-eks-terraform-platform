# CLAUDE.md – working in aws-eks-terraform-platform

Public portfolio repository. Terraform for an EKS platform on AWS that is never applied from here. Treat everything you write as published.

## Architecture
- `main.tf` wires the modules in `modules/`:
  - vpc
  - eks (private API, KMS, IMDSv2 with hop limit 1)
  - rds (RDS or Aurora, TLS, password managed by Secrets Manager)
  - ecr (immutable, KMS, scan on push)
  - jenkins (IRSA, Kaniko)
  - argo_cd, monitoring, s3-backend
- `bootstrap/`: one-time state bucket and lock table. `backend.tf`: S3 + DynamoDB in eu-north-1.
- `tests/security.tftest.hcl`: security regression tests with mocked providers.
- `charts/django-app` and `Django/`: sample app with settings from the environment and `/health/` and `/ready/` probes.
- CI in `.github/workflows/terraform.yml`: fmt, validate, test, Checkov (blocking) and tflint.
- GitHub Actions are pinned to SHAs, and Dependabot keeps them current.

## Always
- Keep secure defaults: nodes and database in private subnets, KMS encryption, TLS to the database, least-privilege IAM and IRSA.
- Do not add new `0.0.0.0/0` ingress. The `*load_balancer_source_ranges` defaults for Jenkins and Argo CD are a known open item for the owner.
- When you add or change a security default, add or update an assertion in `tests/security.tftest.hcl`.
- A Checkov skip needs `#checkov:skip=<ID>: <reason>` next to the resource and a line in the README hardening log.
- Pin new GitHub Actions to a full commit SHA with the version as a comment. Keep `permissions: contents: read`.
- Use placeholders only in `terraform.tfvars.example` and `Django/.env.example`.
- Keep changes small, with one topic per pull request, and explain what changed and why for the README log.

## Never
- Run `terraform apply`, `destroy`, `import` or `state`.
- Run `terraform init` with a backend. Use `-backend=false`.
- Run `aws`, `kubectl` or `helm` against a real account.
- Read or create `*.tfvars`, `*.tfstate*`, plan files, `.env` or cloud credentials.
- Hardcode secrets, passwords, real account IDs, ARNs, IP addresses or domains of real systems.
- Weaken a test, remove an assertion or add a Checkov skip just to make CI pass.
- Change provider or module versions, or add providers, modules, Helm charts or Python packages, without approval.
- Use employer infrastructure, naming or data.

## Verification
All must pass before you propose a change. Report the real result:
```bash
terraform fmt -check -recursive
terraform init -backend=false && terraform validate
terraform test
tflint --init && tflint --recursive --format compact
checkov -d . --framework terraform --compact --quiet
```
- If a tool is missing or blocked, say so. Never report a check as passed if it did not run.
- `tflint --init` downloads plugins from GitHub, which the local sandbox blocks. Ask the owner to run it.
