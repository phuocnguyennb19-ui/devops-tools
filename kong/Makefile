# Run `make` or `make help` to list the commands.
# docker compose reads compose.yml and .env from this folder on its own.
SHELL         := /bin/bash
.SHELLFLAGS   := -eo pipefail -c
.DEFAULT_GOAL := help

COMPOSE := docker compose
IMAGES   = $(shell $(COMPOSE) --profile tools config --images | sort -u)
DECK_IMAGE = $(shell printf '%s\n' $(IMAGES) | grep '/kong-deck:')
DECK     = $(COMPOSE) run --rm deck
comma   := ,

# Shared PostgreSQL (../postgres), or the stack's own one after `scripts/init.sh --own-db` (compose.db.yml).
OWN_DB       := $(shell grep -qE '^COMPOSE_FILE=.*compose\.db\.yml' .env 2>/dev/null && echo yes)
PG_CONTAINER := $(if $(OWN_DB),kong-db,postgres)
PG_SECRET    := $(if $(OWN_DB),secrets/kong_pg_password,../postgres/secrets/kong_pg_password)
PG_SECRET_FIX := $(if $(OWN_DB),scripts/init.sh --own-db,../postgres/scripts/provision.sh secrets$(comma) then apply)

.PHONY: help secrets check build scan scan-all up down ps logs diff sync consumer backup migrate

help: ## List the commands
	@awk -F':.*## ' '/^[a-z-]+:.*## /{printf "  make %-10s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# ---- setup and checks
secrets: ## Check the database password exists
	@[[ -s $(PG_SECRET) ]] || { echo "$(PG_SECRET) missing: run $(PG_SECRET_FIX)"; exit 1; }

check: ## Offline checks: Dockerfiles, kong.yaml, custom plugins, compose.yml
	hadolint Dockerfile image/deck/Dockerfile
	docker run --rm --read-only --network none -v "$(CURDIR)/config:/config:ro" \
	  $(DECK_IMAGE) file validate /config/kong.yaml
	scripts/check-plugins.sh
	$(COMPOSE) config --quiet

build: ## Build the images (kong, deck)
	$(COMPOSE) --profile tools build --pull

scan: ## Fail if any image has a CVE with a fix available
	@for img in $(IMAGES); do echo "== $$img"; \
	  trivy image -q --scanners vuln --ignore-unfixed --exit-code 1 "$$img"; done
	trivy config -q --severity HIGH,CRITICAL --exit-code 1 .

scan-all: ## List every CVE, including ones with no fix yet
	@for img in $(IMAGES); do echo "== $$img"; trivy image -q --scanners vuln "$$img"; done

# ---- run
up: secrets ## Start or update the stack (runs migrations first)
	$(COMPOSE) up -d --build --wait kong

down: ## Stop the stack (the database volume is kept)
	$(COMPOSE) down

ps: ## Show container status
	$(COMPOSE) ps -a

logs: ## Follow Kong logs
	$(COMPOSE) logs -f --tail=200 kong

# ---- gateway config (config/kong.yaml)
diff: ## Preview what sync would change
	$(DECK) gateway diff /config/kong.yaml

sync: ## Apply config/kong.yaml to Kong
	$(DECK) gateway sync /config/kong.yaml

consumer: ## Create an API client: make consumer NAME=<name> (key printed once)
	@[[ "$(NAME)" =~ ^[a-z0-9][a-z0-9_-]{1,62}$$ ]] || { echo "usage: make consumer NAME=<name>  (a-z 0-9 _ -)"; exit 1; }
	@key="$$(openssl rand -hex 32)"; \
	printf '_format_version: "3.0"\nconsumers:\n  - username: %s\n    keyauth_credentials:\n      - key: %s\n' "$(NAME)" "$$key" \
	  | $(COMPOSE) run --rm -T deck gateway apply - > /dev/null; \
	echo "consumer $(NAME) created. API key (shown once, store it in your secret manager):"; echo "$$key"

# ---- maintenance
backup: ## Dump the database to backups/ (file mode 0600)
	@install -d -m 0700 backups
	@f="backups/kong-$$(date +%Y%m%d-%H%M%S).dump"; umask 077; \
	docker exec -i $(PG_CONTAINER) sh -c 'PGPASSWORD="$$(cat /run/secrets/kong_pg_password)" exec pg_dump -h 127.0.0.1 -U kong -d kong -Fc' > "$$f"; \
	echo "$$f ($$(wc -c < "$$f" | tr -d ' ') bytes)"

migrate: ## After a Kong upgrade: run pending migrations, then finish them
	$(COMPOSE) run --rm kong-migrations kong migrations up
	$(COMPOSE) run --rm kong-migrations kong migrations finish
