#!/bin/bash
set -euo pipefail

# Write build time, size and layer count of an image to the GitHub step summary.
#
# Usage:
#   ./scripts/ci-summary.sh <image> <seconds>

SIZE="$(sudo podman image inspect --format '{{.Size}}' "$1")"
LAYERS="$(sudo podman image inspect --format '{{len .RootFS.Layers}}' "$1")"
{
    echo "| build time | image size | layers |"
    echo "|---|---|---|"
    echo "| $(($2 / 60))m $(($2 % 60))s | $(numfmt --to=iec "$SIZE") | $LAYERS |"
} >> "$GITHUB_STEP_SUMMARY"
