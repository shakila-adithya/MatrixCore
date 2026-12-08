#!/usr/bin/env bash
# Full regression: matrix engines, UART blocks, neural network, Python samples.
#
#   bash scripts/run_iverilog_regression.sh
set -euo pipefail

SUITE=regression
source "$(dirname "$0")/lib_sim.sh"

echo "MatrixCore Automated Regression"

# Matrix engines and arithmetic
run_test tb_mac_pe \
    "MAC AND PE TESTS PASSED"

run_test tb_matrix_engines \
    "ALL MATRIX ENGINE TESTS PASSED"

run_test tb_matrix_advanced \
    "ALL ADVANCED MATRIX TESTS PASSED: 63 completed jobs, 27 reset aborts"

# UART blocks
run_test tb_uart_tx_advanced \
    "ALL UART TX ADVANCED TESTS PASSED: 512 byte frames, 2 reset recovery frames"

run_test tb_uart_rx_advanced \
    "ALL UART RX ADVANCED TESTS PASSED: 528 valid frames, 4 framing errors, 2 false starts, 2 reset aborts"

# Matrix-only Python host (kept as a standalone tool)
echo "Running Python matrix reference test"
python3 software/matrix_only/matrixcore_host.py \
    --input software/matrix_only/example.json --relu \
    2>&1 | tee "$LOG/python_reference.log"

grep -Fxq \
    "CPU reference: [[8, 6, 4, 0], [-1, 3, -2, 0], [2, 2, 3, -1], [2, -5, -4, 3]]" \
    "$LOG/python_reference.log"

grep -Fxq \
    "Host ReLU output: [[8, 6, 4, 0], [0, 3, 0, 0], [2, 2, 3, 0], [2, 0, 0, 3]]" \
    "$LOG/python_reference.log"

echo "PASS: Python reference and ReLU"

# Mode A: pretrained network
bash scripts/run_inference_verification.sh

# Mode B: the chip that trains itself
bash scripts/run_training_verification.sh

echo "========================================"
echo "ALL MATRIXCORE REGRESSION TESTS PASSED"
echo "Matrix and UART suites: 5/5, inference suites: 5/5, training suites: 2/2"
echo "Logs: $LOG"
echo "========================================"
