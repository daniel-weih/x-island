#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
OUTPUT_DIR="$ROOT_DIR/.build/parser-checks"
OUTPUT="$OUTPUT_DIR/ParserChecks"
SCREENSHOT_OUTPUT_DIR="$ROOT_DIR/.build/screenshot-checks"
SCREENSHOT_OUTPUT="$SCREENSHOT_OUTPUT_DIR/ScreenshotChecks"
MODULE_CACHE="$ROOT_DIR/.build/test-module-cache"

"$ROOT_DIR/scripts/test-resources.sh"
"$ROOT_DIR/scripts/test-installer.sh"

mkdir -p "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR/x-island_XIsland.bundle"
cp "$ROOT_DIR/Sources/XIsland/Resources/ModelTokenPrices.json" "$OUTPUT_DIR/x-island_XIsland.bundle/"
mkdir -p "$SCREENSHOT_OUTPUT_DIR"
swiftc \
    -module-cache-path "$MODULE_CACHE" \
    -parse-as-library \
    "$ROOT_DIR/Sources/XIsland/CodexModels.swift" \
    "$ROOT_DIR/Sources/XIsland/AppResources.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandQuotaProvider.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexModelConfiguration.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandLanguage.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandPopoverContent.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandDisplaySelection.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexUsageTimeline.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexExecutableLocator.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexLauncher.swift" \
    "$ROOT_DIR/Sources/XIsland/IslandIdentity.swift" \
    "$ROOT_DIR/Sources/XIsland/LaunchAtLoginSetting.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexStatusPayloadParser.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexRolloutLineReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadSettingsReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadServiceTierReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexThreadActivityReader.swift" \
    "$ROOT_DIR/Sources/XIsland/CodexDailyTokenUsageReader.swift" \
    "$ROOT_DIR/Tests/ParserChecks/main.swift" \
    -o "$OUTPUT"

"$OUTPUT"

swiftc \
    -module-cache-path "$MODULE_CACHE" \
    -parse-as-library \
    "$ROOT_DIR/Sources/XIsland/IslandScreenshotService.swift" \
    "$ROOT_DIR/Tests/ScreenshotChecks/main.swift" \
    -o "$SCREENSHOT_OUTPUT"

"$SCREENSHOT_OUTPUT"

"$ROOT_DIR/scripts/test-configuration.sh"
"$ROOT_DIR/scripts/test-runtime.sh"
"$ROOT_DIR/scripts/test-packaging.sh"
