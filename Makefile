.PHONY: install lint test test-alerts test-deploy up down logs size health k8s-demo

install:
	pip install -r requirements-dev.txt

lint:
	flake8 app tests gunicorn.conf.py
	shellcheck system_health.sh scripts/*.sh tests/*.sh

test:
	pytest --cov=app --cov-report=term-missing --cov-fail-under=80

test-alerts:
	docker run --rm --entrypoint promtool -v "$(CURDIR)/monitoring/prometheus:/etc/prometheus:ro" prom/prometheus:v2.55.1 check rules /etc/prometheus/alerts.yml
	docker run --rm --entrypoint promtool -v "$(CURDIR)/monitoring/prometheus:/etc/prometheus:ro" prom/prometheus:v2.55.1 test rules /etc/prometheus/tests/alerts_test.yml

test-deploy:
	bash tests/test_deploy.sh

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
