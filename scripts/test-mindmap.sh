#!/bin/bash
# Drives real mind map windows on a throw-away outline. Pass an empty folder to keep the result and screenshots.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
DIR="${1:-$(mktemp -d)}"
"$(swift build --show-bin-path)/Outliner" --test-mind-map "$DIR"
