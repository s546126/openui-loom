#!/usr/bin/env bash
set -euo pipefail

# Runs full macOS verification for openui-loom:
#   1. Exports all 3 built-in demo scripts (.oui -> .loom + .test.loom + .mock.json)
#   2. Runs `loomc check --trust untrusted`, `loomc test --trust untrusted`,
#      and `loomc shot --trust untrusted --all`
#
# Usage:
#   ./scripts/verify-loomc.sh [path/to/Loom]
#
# If no Loom checkout path is passed, uses the SwiftPM checkout under .build/checkouts/Loom.
# Set SHOTS_DIR to override the default output directory (docs/shots).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${ROOT_DIR}/exports"
SHOTS_DIR="${SHOTS_DIR:-${ROOT_DIR}/docs/shots}"

echo "==> 1. Exporting demo .loom screens via openui-loom-cli..."
swift run --package-path "${ROOT_DIR}" openui-loom-cli export-demos "${OUT_DIR}"

LOOM_DIR="${1:-${ROOT_DIR}/.build/checkouts/Loom}"
if [[ ! -d "${LOOM_DIR}" ]]; then
  echo "ERROR: Loom checkout not found at ${LOOM_DIR}. Run 'swift build' first or pass path/to/Loom."
  exit 1
fi

echo "==> 2. Building loomc from ${LOOM_DIR} (isolated scratch path)..."
LOOMC_SCRATCH="${ROOT_DIR}/.build/loomc-scratch"
swift build --package-path "${LOOM_DIR}" --scratch-path "${LOOMC_SCRATCH}" --product loomc
LOOMC_BIN="${LOOMC_SCRATCH}/debug/loomc"

mkdir -p "${SHOTS_DIR}"

for demo in tokyo_weekend metrics_dashboard interactive_form; do
  SCREEN="${OUT_DIR}/${demo}.loom"
  echo "==> 3. loomc check --trust untrusted ${SCREEN}"
  "${LOOMC_BIN}" check --trust untrusted "${SCREEN}"

  echo "==> 4. loomc test --trust untrusted ${SCREEN}"
  "${LOOMC_BIN}" test --trust untrusted "${SCREEN}"

  echo "==> 5. loomc shot --trust untrusted ${SCREEN} --all ${SHOTS_DIR}"
  "${LOOMC_BIN}" shot --trust untrusted "${SCREEN}" --all "${SHOTS_DIR}"
done

echo "==> All loomc check / test / shot verifications passed! Screenshots saved in ${SHOTS_DIR}"
