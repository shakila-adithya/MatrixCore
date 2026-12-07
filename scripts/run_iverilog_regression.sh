#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")/.."

BUILD="build/iverilog"
LOG="reports/verification/regression/$(date +%Y%m%d_%H%M%S)"

mkdir -p "$BUILD" "$LOG"

run_test() {
    local name="$1"
    local expected="$2"

    echo "========================================"
    echo "Running $name"
    echo "========================================"

    iverilog -g2012 -Wall \
        -s "$name" \
        -o "$BUILD/$name.vvp" \
        rtl/*.v \
        "simulation/$name.sv" \
        2>&1 | tee "$LOG/${name}_compile.log"

    vvp "$BUILD/$name.vvp" \
        2>&1 | tee "$LOG/${name}.log"

    grep -Fxq "$expected" "$LOG/${name}.log"

    echo "PASS: $name"
}

echo "MatrixCore Automated Regression"

run_test tb_mac_pe \
    "MAC AND PE TESTS PASSED"

run_test tb_matrix_engines \
    "ALL MATRIX ENGINE TESTS PASSED"

run_test tb_matrixcore_uart \
    "UART INTEGRATION TEST PASSED"

run_test tb_matrix_advanced \
    "ALL ADVANCED MATRIX TESTS PASSED: 63 completed jobs, 27 reset aborts"

echo "Running Python reference test"

python3 software/matrixcore_host.py \
    --input software/example.json --relu \
    2>&1 | tee "$LOG/python_reference.log"

grep -Fxq \
    "CPU reference: [[8, 6, 4, 0], [-1, 3, -2, 0], [2, 2, 3, -1], [2, -5, -4, 3]]" \
    "$LOG/python_reference.log"

grep -Fxq \
    "Host ReLU output: [[8, 6, 4, 0], [0, 3, 0, 0], [2, 2, 3, 0], [2, 0, 0, 3]]" \
    "$LOG/python_reference.log"

echo "PASS: Python reference and ReLU"

echo "========================================"
echo "ALL MATRIXCORE REGRESSION TESTS PASSED"
echo "RTL test suites: 4/4"
echo "Python reference sample: PASS"
echo "Logs: $LOG"
echo "========================================"
