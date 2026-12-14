#!/usr/bin/env bash
set -euo pipefail

# Runs full macOS verification for openui-loom:
#   1. Exports all 3 built-in demo scripts (.oui -> .loom + .test.loom + .mock.json)
#   2. Runs `loomc check`, `loomc test --trust untrusted`, and `loomc shot --all`
#
# Usage:
#   ./scripts/verify-loomc.sh [path/to/Loom]
#
# If no Loom checkout path is passed, uses the SwiftPM checkout under .build/checkouts/Loom.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${ROOT_DIR}/exports"
SHOTS_DIR="${ROOT_DIR}/shots"

echo "==> 1. Exporting demo .loom screens via openui-loom-cli..."
swift run openui-loom-cli export-demos "${OUT_DIR}"

LOOM_DIR="${1:-${ROOT_DIR}/.build/checkouts/Loom}"
if [[ ! -d "${LOOM_DIR}" ]]; then
  echo "ERROR: Loom checkout not found at ${LOOM_DIR}. Run 'swift build' first or pass path/to/Loom."
  exit 1
fi

echo "==> 2. Building loomc from ${LOOM_DIR}..."
LOOMC_BIN="${LOOM_DIR}/.build/debug/loomc"
if [[ ! -x "${LOOMC_BIN}" ]]; then
  (cd "${LOOM_DIR}" && swift build --product loomc)
fi

mkdir -p "${SHOTS_DIR}"

for demo in tokyo_weekend metrics_dashboard interactive_form; do
  SCREEN="${OUT_DIR}/${demo}.loom"
  echo "==> 3. loomc check --trust untrusted ${SCREEN}"
  "${LOOMC_BIN}" check --trust untrusted "${SCREEN}"

  echo "==> 4. loomc test --trust untrusted ${SCREEN}"
  "${LOOMC_BIN}" test --trust untrusted "${SCREEN}"

  echo "==> 5. loomc shot ${SCREEN} --all ${SHOTS_DIR}"
  "${LOOMC_BIN}" shot "${SCREEN}" --all "${SHOTS_DIR}"
done

echo "==> All loomc check / test / shot verifications passed! Screenshots saved in ${SHOTS_DIR}"
