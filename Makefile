# Fork workflow. Everything real lives in scripts/fork.sh; see FORK.md.
# VERSION=vX.Y.Z picks an upstream tag (default: newest stable release).

FORK := ./scripts/fork.sh

.DEFAULT_GOAL := help
.PHONY: help status outdated fetch apply report verify save upgrade image smoke live lint clean

help: ## list targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | sed -E 's/^([a-z-]+):.*## (.*)/  make \1\t\2/'

status: ## is there a newer upstream release than UPSTREAM_VERSION?
	@$(FORK) status

outdated: ## newest PyPI / Docker Hub versions of what the fork pins
	@$(FORK) outdated

fetch: ## shallow-fetch the upstream tag into build/
	@$(FORK) fetch $(VERSION)

apply: ## fresh upstream tree + overlay (files, patches, deps); stops on conflicts
	@$(FORK) apply $(VERSION)

report: ## upstream changes (old -> new) in the paths the fork depends on
	@$(FORK) report $(VERSION)

verify: ## lock check + ruff + tests on build/ (FULL=1: whole suite)
	@$(FORK) verify

save: ## regenerate overlay/ from build/ and record UPSTREAM_VERSION
	@$(FORK) save

upgrade: ## ONE SHOT: apply + report + verify + save (default: latest release)
	@$(FORK) upgrade $(VERSION)

image: ## docker build of build/ (TAG=... overrides the date tag)
	@$(FORK) image

smoke: ## run the built image and parse real samples with the fork parser
	@$(FORK) smoke

live: ## tests against a real Gotenberg (the image pinned in deploy/docker-compose.yml)
	@$(FORK) live

lint: ## checks on THIS repo (secrets, patches, compose, docs vs targets)
	@./scripts/check-repo.sh

clean: ## delete build/ and the build virtualenv
	@$(FORK) clean
