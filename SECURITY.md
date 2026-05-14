# Security Policy

## Reporting a Vulnerability

Do **not** open a public GitHub issue for security vulnerabilities.

Please report security issues by opening a [GitHub Security Advisory](../../security/advisories/new) (private disclosure). Include:

- Description of the vulnerability
- Steps to reproduce
- Potential impact
- Suggested fix (if any)

You will receive a response within 72 hours.

## Scope

This repository contains infrastructure-as-code and a sample application. Security issues in scope include:

- IAM policies that are overly permissive
- Secrets or credentials accidentally committed
- Security group rules that expose resources unnecessarily
- Container image vulnerabilities in the sample `app/`
- Insecure defaults in Terraform modules

## Out of Scope

- Vulnerabilities in third-party dependencies (report to the upstream project)
- Issues that require physical access to AWS infrastructure
- Social engineering attacks

## Security Best Practices for Users

Before deploying this project:

1. Review all IAM policies in `terraform/modules/` and `terraform/environments/`
2. Ensure `terraform.tfvars` is gitignored and never committed
3. Rotate `db_password` regularly
4. Enable AWS GuardDuty and CloudTrail in production
5. Restrict `admin_iam_users` to only those who need cluster access
