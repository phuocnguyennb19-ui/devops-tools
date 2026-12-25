# OpenResty gateway: local build, validation and the Docker Compose runtime.
#   make help

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

IMAGE_REGISTRY ?= registry.example.com/devops
IMAGE        ?= $(IMAGE_REGISTRY)/openresty-gateway:1.0.0
COMPOSE_FILE := deploy/compose/compose.yml
COMPOSE      := docker compose -f $(COMPOSE_FILE) --env-file .env

.PHONY: help build test compose-config up down reload ps logs

help: ## List targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-15s %s\n", $$1, $$2}'

build: ## Build the gateway image (empty build context, see .dockerignore)
	docker build -t $(IMAGE) .

# Same mounts as compose, so this checks exactly what the container would load.
test: ## openresty -t and luajit -bl against config/ inside the image
	docker run --rm --read-only --tmpfs /tmp:uid=10001,gid=10001,mode=1770 \
	  --tmpfs /var/cache/nginx:uid=10001,gid=10001 \
	  -v "$(CURDIR)/config/nginx/nginx.conf:/usr/local/openresty/nginx/conf/nginx.conf:ro" \
	  -v "$(CURDIR)/config/nginx/conf.d:/usr/local/openresty/nginx/conf/conf.d:ro" \
	  -v "$(CURDIR)/config/nginx/whitelist:/usr/local/openresty/nginx/conf/whitelist:ro" \
	  -v "$(CURDIR)/config/nginx/snippets:/usr/local/openresty/nginx/conf/snippets:ro" \
	  -v "$(CURDIR)/config/lua:/opt/app/lua:ro" \
	  $(IMAGE) sh -c 'openresty -t && for f in /opt/app/lua/*.lua; do luajit -bl "$$f" >/dev/null; done'

# --quiet: the full render prints every interpolated .env value.
compose-config: ## Validate the compose file without printing it
	$(COMPOSE) config --quiet && echo "compose config: ok"

# The targets below touch the running gateway: run them deliberately.
up: test ## Start the gateway with Docker Compose (needs .env and the external network devops-net)
	$(COMPOSE) up -d

down: ## Stop and remove the container (keeps the cache volume)
	$(COMPOSE) down

reload: ## Test then hot-reload config inside the running container
	$(COMPOSE) exec openresty openresty -t
	$(COMPOSE) exec openresty openresty -s reload

ps: ## Container status and health
	$(COMPOSE) ps

logs: ## Last 200 log lines
	$(COMPOSE) logs --tail 200 openresty
