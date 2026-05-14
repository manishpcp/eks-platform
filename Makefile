.PHONY: help setup deploy-infra deploy-app deploy validate scale-test clean clean-force

ENV    ?= dev
REGION ?= us-east-1

help:
	@echo "Usage: make deploy ENV=dev"
	@echo ""
	@echo "Targets:"
	@echo "  deploy      - Full deploy: setup + infra + app (single command)"
	@echo "  deploy-infra- Terraform apply only"
	@echo "  deploy-app  - Build image, install ALB controller, apply k8s manifests"
	@echo "  validate    - Validate running deployment"
	@echo "  scale-test  - Run load test"
	@echo "  clean       - Destroy all resources (10s countdown)"
	@echo "  clean-force - Destroy all resources immediately (no countdown)"

setup:
	@bash scripts/setup.sh $(ENV)

check-password:
	@DB_PASS=$$(grep '^db_password' terraform/environments/$(ENV)/terraform.tfvars | sed 's/.*=[ ]*//' | tr -d '"' | tr -d "'" | tr -d ' '); \
	if [ -z "$$DB_PASS" ] || [ "$$DB_PASS" = "CHANGE_ME_TO_SECURE_PASSWORD" ]; then \
		echo "ERROR: db_password is not set in terraform/environments/$(ENV)/terraform.tfvars"; \
		echo "       Edit the file and set a real password, then re-run."; \
		exit 1; \
	fi

deploy-infra: setup check-password
	@terraform -chdir=terraform/environments/$(ENV) apply -auto-approve -var-file=terraform.tfvars

deploy-app: check-password
	@bash scripts/deploy-app.sh $(ENV) $(REGION)

deploy: check-password deploy-infra deploy-app

validate:
	@bash scripts/validate.sh

scale-test:
	@bash scripts/scale-test.sh

clean:
	@bash scripts/clean.sh $(ENV) $(REGION)

clean-force:
	@SKIP_WAIT=1 bash scripts/clean.sh $(ENV) $(REGION)
