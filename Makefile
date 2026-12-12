.PHONY: install lint test up down logs size health k8s-demo

install:
	pip install -r requirements-dev.txt

lint:
	flake8 app tests gunicorn.conf.py
	shellcheck system_health.sh scripts/*.sh

test:
	pytest --cov=app --cov-report=term-missing --cov-fail-under=80

up:
	@test -f .env || cp .env.example .env
	docker compose up -d --build

down:
	docker compose down

logs:
	docker compose logs -f app

size:
	@docker image ls devops-task --format 'devops-task:{{.Tag}} {{.Size}}'

health:
	./system_health.sh --log-file /tmp/health_log.txt

k8s-demo:
	./scripts/k8s-demo.sh
