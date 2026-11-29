.PHONY: test lint run build tf-bootstrap tf-init tf-plan tf-apply tf-destroy loadgen fmt

test:
	cd app && pip install -q -r requirements-dev.txt && pytest -q

# FEATURE: Lint target using ruff (fast Python linter).
lint:
	pip install -q ruff && ruff check app/ && ruff format --check app/

# FEATURE: Auto-format Python code.
fmt:
	pip install -q ruff && ruff check --fix app/ && ruff format app/

run:
	cd app && uvicorn main:app --reload --port 8000

build:
	docker build -t opspulse-app:local app

tf-bootstrap:
	cd infra/bootstrap && terraform init && terraform apply

tf-init:
	cd infra/envs/dev && terraform init -backend-config=backend.hcl

tf-plan:
	cd infra/envs/dev && terraform plan

tf-apply:
	cd infra/envs/dev && terraform apply

tf-destroy:
	cd infra/envs/dev && terraform destroy

loadgen:
	./scripts/loadgen.sh $(URL)
