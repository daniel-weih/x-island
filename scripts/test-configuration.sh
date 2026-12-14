#!/bin/zsh
set -euo pipefail
ROOT_DIR="${0:A:h:h}"
OUTPUT_DIR="$ROOT_DIR/.build/configuration-checks"
mkdir -p "$OUTPUT_DIR/x-island_XIsland.bundle"
cp "$ROOT_DIR/Sources/XIsland/Resources/ModelTokenPrices.json" "$OUTPUT_DIR/x-island_XIsland.bundle/"
RUNTIME_SDK="${SDKROOT:-$(xcrun --show-sdk-path)}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$OUTPUT_DIR/ModuleCache}"
swiftc -sdk "$RUNTIME_SDK" -parse-as-library \
    "$ROOT_DIR/Sources/XIsland/CodexModels.swift" \
    "$ROOT_DIR/Sources/XIsland/AppResources.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandQuotaProvider.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexModelConfiguration.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexExecutableLocator.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexAppServerClient.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexStatusPayloadParser.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexRolloutLineReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadSettingsReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexConfigurationRefresh.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexArtificialAnalysis.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandIdentity.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandDataMigration.swift" \
    "$ROOT_DIR/Sources/XIsland/AgyUsageReader.swift" \
    "$ROOT_DIR/Sources/XIsland/KimiQuotaReader.swift" \
    "$ROOT_DIR/Sources/XIsland/RefreshCLI.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexRefreshInference.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexModelRefresh.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexConfigurationService.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandNavigation.swift" \
    "$ROOT_DIR/Tests/ConfigurationChecks/Fixtures.swift" \
    "$ROOT_DIR/Tests/ConfigurationChecks/ModelRefreshChecks.swift" \
    "$ROOT_DIR/Tests/ConfigurationChecks/main.swift" \
    -o "$OUTPUT_DIR/ConfigurationChecks"

"$OUTPUT_DIR/ConfigurationChecks" "$ROOT_DIR" "$@"
