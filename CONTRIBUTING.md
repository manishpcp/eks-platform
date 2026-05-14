# Contributing

Thank you for considering a contribution to eks-platform.

## Reporting Issues

Before opening an issue, check [docs/troubleshooting.md](docs/troubleshooting.md) — your problem may already be documented with a fix.

When opening an issue, include:
- Operating system and shell (Windows/Git Bash, macOS, Linux)
- Output of `terraform version`, `aws --version`, `kubectl version --client`
- The exact error message and the command that produced it
- Which step failed (setup / deploy-infra / deploy-app / clean)

## Pull Requests

1. Fork the repository and create a branch from `main`
2. Make your changes — keep them focused on a single concern
3. Test your changes end-to-end with `make deploy ENV=dev` and `make clean ENV=dev`
4. Update the relevant doc in `docs/` if your change affects behaviour
5. Open a PR against `main` with a clear description of what changed and why

## Local Development Setup

```bash
# Python app
cd app
python -m venv .venv
source .venv/bin/activate        # Windows: .venv\Scripts\activate
pip install -r requirements.txt -r requirements-dev.txt

# Run tests (requires a local PostgreSQL instance)
DATABASE_URL=postgresql://user:pass@localhost:5432/testdb pytest tests/ -v

# Lint
black app/
isort app/
flake8 app/ --select=E9,F63,F7,F82
```

```bash
# Terraform validation (no AWS credentials needed)
terraform -chdir=terraform/environments/dev init -backend=false
terraform -chdir=terraform/environments/dev validate
terraform -chdir=terraform/environments/dev fmt -check -recursive
```

## What Not to Submit

- Changes to `terraform/environments/*/terraform.tfvars` — this file is gitignored and personal
- Hardcoded AWS account IDs, IP addresses, or resource IDs
- Credentials, passwords, or secrets of any kind
- Changes that break `make deploy ENV=dev` end-to-end

## Code Style

- Terraform: run `terraform fmt` before committing
- Python: `black` for formatting, `isort` for imports
- Shell scripts: `set -e` at the top, quote all variables, use `|| true` for optional commands
- YAML: 2-space indent, no trailing spaces
