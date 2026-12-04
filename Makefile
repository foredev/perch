.DEFAULT_GOAL := help
.PHONY: help test run app acknowledgements release release-upload bundle-test check clean

help: ## Show available targets
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*##' '{printf "  %-12s %s\n", $$1, $$2}'

test: ## Run the PerchCore test suite
	swift test

run: ## Build and run Perch from the terminal (no bundle)
	swift run Perch

icon: ## Regenerate Resources/Perch.icns from scripts/icon/make-icon.swift
	./scripts/icon/build-icns.sh

app: ## Build dist/Perch.app, ad-hoc signed
	./scripts/build-app.sh

release: ## Build, sign and validate dist/Perch.pkg for the App Store (docs/app-store/releasing.md)
	./scripts/release.sh

release-upload: ## As release, then upload the package to App Store Connect
	./scripts/release.sh --upload

acknowledgements: ## Regenerate Resources/Acknowledgements.txt after changing dependencies
	./scripts/acknowledgements.sh

bench: ## Run the throughput guards in release and print the figures
	swift test -c release --filter ThroughputTests 2>&1 | grep -E 'ingest:|bounded:|explosion:|concurrent:|with drain:'

bundle-test: ## Build the .app and verify a test copy launches (leaves your data alone)
	./Tests/scripts/test-build-app.sh

check: test bundle-test ## Everything: unit tests plus bundle verification

clean: ## Remove build products
	rm -rf .build dist
