.DEFAULT_GOAL := help
.PHONY: help test run app acknowledgements release release-upload release-record bundle-test check clean

help: ## Show available targets
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*##' '{printf "  %-12s %s\n", $$1, $$2}'

test: ## Run the PerchCore test suite
	swift test

run: ## Build and run Perch from the terminal (no bundle)
	swift run Perch

icon: ## Regenerate Resources/Perch.icns and the DEV-badged Resources/PerchDev.icns
	./scripts/icon/build-icns.sh

app: ## Build dist/Perch.app as Perch Dev (dev.fore.perch.dev), ad-hoc signed
	./scripts/build-app.sh

release: ## Build, sign and validate dist/Perch.pkg for the App Store (docs/app-store/releasing.md)
	./scripts/release.sh

release-upload: ## As release from a clean main, then upload, tag v<version> and draft a GitHub Release
	./scripts/release.sh --upload

release-record: ## Only tag and draft the GitHub Release for the uploaded commit, when that failed after an upload
	./scripts/release.sh --record-only

acknowledgements: ## Regenerate Resources/Acknowledgements.txt after changing dependencies
	./scripts/acknowledgements.sh

bench: ## Run the throughput guards in release and print the figures
	swift test -c release --filter ThroughputTests 2>&1 | grep -E 'ingest:|bounded:|explosion:|concurrent:|with drain:'

bundle-test: ## Build the .app and verify a test copy launches (leaves your data alone)
	./Tests/scripts/test-build-app.sh

check: test bundle-test ## Everything: unit tests plus bundle verification

clean: ## Remove build products
	rm -rf .build dist
