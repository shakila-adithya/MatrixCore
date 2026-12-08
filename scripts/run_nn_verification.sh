#!/usr/bin/env bash
# Verifies the neural network design: weights file, ReLU, inference core
# (all three engines), the UART top level, and the Python host.
#
#   bash scripts/run_nn_verification.sh
set -euo pipefail

SUITE=nn
source "$(dirname "$0")/lib_sim.sh"

echo "Checking generated weights ROM"
python3 scripts/generate_nn_weights.py --check

run_test tb_relu_clamp \
    "RELU CLAMP TESTS PASSED: 615 values"

run_test tb_nn_inference_core \
    "ALL NN INFERENCE CORE TESTS PASSED: 3 engines x 7065 inferences"

run_test tb_neuralcore_uart \
    "ALL NEURALCORE UART TESTS PASSED: 17 requests answered"

echo "Running Python host tests"
(cd software && python3 test_neuralcore_host.py) 2>&1 | tee "$LOG/python_neuralcore_host.log"
grep -q "^OK" "$LOG/python_neuralcore_host.log"

echo "========================================"
echo "ALL NEURAL NETWORK TESTS PASSED"
echo "RTL suites: 3/3, weights check and Python tests: PASS"
echo "Logs: $LOG"
echo "========================================"
