#!/usr/bin/env bash
# Mode A physical controls, board display, and legacy UART compatibility.
set -euo pipefail

SUITE=inference_dual
source "$(dirname "$0")/lib_sim.sh"

python3 scripts/generate_iris_examples.py --check
run_test tb_inference_dual_display "DUAL DISPLAY TESTS PASSED"
run_test tb_inference_dual_top "DUAL BOARD CONTROL AND LEGACY UART TESTS PASSED"
echo "PASS: dual-control display and board integration suites"
echo "Logs: $LOG"
