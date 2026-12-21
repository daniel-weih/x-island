#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
OUTPUT_DIR="$ROOT_DIR/.build/runtime-checks"
mkdir -p "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR/x-island_XIsland.bundle"
cp "$ROOT_DIR/Sources/XIsland/Resources/ModelTokenPrices.json" "$OUTPUT_DIR/x-island_XIsland.bundle/"
RUNTIME_SDK="${SDKROOT:-$(xcrun --show-sdk-path)}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$OUTPUT_DIR/ModuleCache}"
swiftc -sdk "$RUNTIME_SDK" -parse-as-library \
    "$ROOT_DIR/Sources/XIsland/CodexModels.swift" \
    "$ROOT_DIR/Sources/XIsland/AppResources.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandQuotaProvider.swift" \
    "$ROOT_DIR/Sources/XIsland/TokenConsumptionActivity.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexModelConfiguration.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandLanguage.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandNavigation.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexUsageTimeline.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexExecutableLocator.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexAppServerClient.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandIdentity.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandDataMigration.swift" \
    "$ROOT_DIR/Sources/XIsland/AgyActivity.swift" \
    "$ROOT_DIR/Sources/XIsland/AgyContextUsageReader.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandPopoverContent.swift" \
    "$ROOT_DIR/Sources/XIsland/AgyLocalUsage.swift" \
    "$ROOT_DIR/Sources/XIsland/AgyUsageReader.swift" \
    "$ROOT_DIR/Sources/XIsland/KimiQuotaReader.swift" \
    "$ROOT_DIR/Sources/XIsland/KimiSessionActivity.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexStatusPayloadParser.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexRolloutLineReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadSettingsReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadServiceTierReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadActivityReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexDailyTokenUsageReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexProfileIdentityProvider.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexStatusViewModel.swift" \
    "$ROOT_DIR/Tests/RuntimeChecks/main.swift" \
    -o "$OUTPUT_DIR/RuntimeChecks"

# The fixture returns no auth token, so profile loading cannot make an HTTP request.
CODEX_CLI_PATH="$ROOT_DIR/Tests/RuntimeChecks/mock-codex.py" "$OUTPUT_DIR/RuntimeChecks"
