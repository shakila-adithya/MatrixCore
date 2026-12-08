#!/usr/bin/env bash
# FPGA-side Mode A UART snapshot tests.
set -euo pipefail

SUITE=uart_snapshot
source "$(dirname "$0")/lib_sim.sh"

python3 -B simulation/inference_dual/snapshot_reference.py | tee "$LOG/snapshot_reference.log"
run_test tb_inference_dual_snapshot "DUAL UART SNAPSHOT TESTS PASSED"
echo "Logs: $LOG"
