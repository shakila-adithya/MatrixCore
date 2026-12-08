#!/usr/bin/env bash
# Verifies Mode A, the pretrained network: generated files, ReLU, bias and shift, the inference
# core (all three engines, against the Python model), the UART top level, and the Python host.
#
#   bash scripts/run_inference_verification.sh
set -euo pipefail

SUITE=inference
source "$(dirname "$0")/lib_sim.sh"

echo "Checking generated files against software/inference/nn_model.json"
python3 scripts/generate_nn_artifacts.py --check

run_test tb_relu_clamp \
    "RELU CLAMP TESTS PASSED: 615 values"

run_test tb_bias_shift \
    "BIAS SHIFT TESTS PASSED: 3139 cases"

run_test tb_nn_inference_core \
    "ALL NN INFERENCE CORE TESTS PASSED: 3 engines x 460 vectors"
grep -Fxq "ONE CORE WITH ALL THREE ENGINES: 1437 runs, results and cycle counts as expected" "$LOG/tb_nn_inference_core.log"

run_test tb_inference_uart \
    "ALL INFERENCE UART TESTS PASSED: 17 requests answered"

run_test tb_inference_uart_engines \
    "ALL ENGINE-SELECT UART TESTS PASSED: 35 requests answered"

run_test tb_board_panel     "ALL BOARD PANEL TESTS PASSED: 54 exact checks"

run_test tb_new_sample_demo \
    "NEW SAMPLE DEMO PASSED: the board says versicolor, same as the Python model"

echo "Running Python host tests"
(cd software/inference && python3 test_run_inference.py) 2>&1 | tee "$LOG/python_run_inference.log"
grep -q "^OK" "$LOG/python_run_inference.log"

echo "========================================"
echo "ALL INFERENCE (MODE A) TESTS PASSED"
echo "RTL suites: 7/7, generated files and Python tests: PASS"
echo "Logs: $LOG"
echo "========================================"
