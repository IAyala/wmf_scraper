.DEFAULT_GOAL := help
.PHONY: help install dev dev-backend dev-frontend build test lint format check \
        docker-build docker-run deploy clean \
        version bump-patch bump-minor bump-major tag release

NPM := npm --prefix frontend
VERSION = $(shell uv version --short)
TAG = v$(VERSION)
# Quote a value for the shell: messages may hold spaces and quotes.
shell_quote = '$(subst ','\'',$(1))'
# Files a version bump changes: what the release commit contains.
VERSION_FILES = pyproject.toml uv.lock frontend/package.json frontend/package-lock.json

help:  ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

install:  ## Install backend and frontend dependencies
	uv sync
	$(NPM) ci

dev:  ## Run backend and frontend dev servers together
	@trap 'kill 0' EXIT; $(MAKE) dev-backend & $(MAKE) dev-frontend & wait

dev-backend:  ## Run the API on :8000 with reload
	ENVIRONMENT=development uv run uvicorn wmf_scraper.main:app --reload --host 0.0.0.0 --port 8000

dev-frontend:  ## Run the Vite dev server on :3000, proxying /api to :8000
	$(NPM) run dev

build:  ## Build the production frontend into frontend/dist
	$(NPM) run build

test:  ## Run the backend test suite with coverage
	uv run pytest --cov --cov-report=term-missing

lint:  ## Lint and type-check both sides
	uv run ruff check .
	uv run ruff format --check .
	uv run mypy
	$(NPM) run typecheck

format:  ## Auto-format the Python code
	uv run ruff check --fix .
	uv run ruff format .

check: lint test  ## Everything CI runs

docker-build:  ## Build the production image
	docker build -t wmf-scraper:local .

docker-run: docker-build  ## Run the production image on :8000 against a local volume
	docker run --rm -p 8000:8000 \
		-v $(PWD)/data:/data \
		-e SESSION_SECRET=local-development-secret \
		-e SUPERADMIN_USERNAME=admin -e SUPERADMIN_PASSWORD=admin \
		wmf-scraper:local

version:  ## Print the current version
	@echo $(VERSION)

bump-patch:  ## Bump the patch version (0.0.1 -> 0.0.2)
	@$(MAKE) --no-print-directory _bump PART=patch

bump-minor:  ## Bump the minor version (0.0.1 -> 0.1.0)
	@$(MAKE) --no-print-directory _bump PART=minor

bump-major:  ## Bump the major version (0.0.1 -> 1.0.0)
	@$(MAKE) --no-print-directory _bump PART=major

_bump: _bump-files
	@echo
	@echo "Now commit the bump and tag it:"
	@echo "    git commit -am 'Release v$$(uv version --short)' && make tag"

_bump-files:
	@uv version --bump $(PART) --frozen
	@uv lock --quiet
	@python3 scripts/sync_version.py

tag:  ## Tag the current commit as vX.Y.Z, optionally with m="message" (push it to trigger a release)
	@git diff --quiet || { echo "Working tree is dirty. Commit the version bump first."; exit 1; }
	@git diff --cached --quiet || { echo "Staged changes present. Commit them first."; exit 1; }
	@test "$$(git show HEAD:pyproject.toml | grep -m1 '^version = ')" = "version = \"$(VERSION)\"" \
		|| { echo "pyproject.toml version $(VERSION) is not committed yet."; exit 1; }
	@git rev-parse -q --verify refs/tags/$(TAG) >/dev/null \
		&& { echo "Tag $(TAG) already exists."; exit 1; } || true
	git tag -a $(TAG) -m $(call shell_quote,$(or $(m),Release $(TAG)))
ifndef RELEASING
	@echo
	@echo "Push it to build and deploy:"
	@echo "    git push origin $(TAG)"
endif

release:  ## Check, commit everything, bump the patch version, tag and push (deploys): make release MESSAGE="What changed"
	@[ -n $(call shell_quote,$(MESSAGE)) ] || { echo 'Usage: make release MESSAGE="What changed"'; exit 1; }
	@[ "$$(git branch --show-current)" = master ] || { echo "Releases are made from master."; exit 1; }
	@$(MAKE) --no-print-directory check
	git add -A
	@git diff --cached --quiet || git commit -m $(call shell_quote,$(MESSAGE))
	@$(MAKE) --no-print-directory _bump-files PART=patch
	git commit -m "Release v$$(uv version --short)" -- $(VERSION_FILES)
	@$(MAKE) --no-print-directory tag RELEASING=1 m=$(call shell_quote,$(MESSAGE))
	git push --atomic origin master "v$$(uv version --short)"

deploy:  ## Deploy to the wmf-scraper Fly app from your machine
	fly deploy

clean:  ## Remove build artefacts and caches
	rm -rf frontend/dist .pytest_cache .ruff_cache .mypy_cache .coverage
	find . -name __pycache__ -type d -prune -exec rm -rf {} +
