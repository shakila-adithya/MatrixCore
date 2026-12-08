#!/usr/bin/env bash
# Verifies Mode B, the network that trains itself on the chip: generated files, the trainer
# core against the Python integer model (bit for bit), the board top through its UART pins,
# and the Python code.
#
#   bash scripts/run_training_verification.sh
set -euo pipefail

SUITE=training
source "$(dirname "$0")/lib_sim.sh"

echo "Checking generated files against software/inference/nn_model.json"
python3 scripts/generate_nn_artifacts.py --check

run_test tb_trainer_core \
    "ALL TRAINER CORE TESTS PASSED: 19 exact checks"

run_test tb_training_uart \
    "ALL TRAINING UART TESTS PASSED: 372 exact checks"

echo "Running Python tests"
python3 training/fpga_trainer_model/test_fixed_point_trainer.py 2>&1 | tee "$LOG/python_fixed_point_trainer.log"
grep -q "^OK" "$LOG/python_fixed_point_trainer.log"
python3 training/fpga_trainer_model/test_quantise_for_inference.py 2>&1 | tee "$LOG/python_quantise.log"
grep -q "^OK" "$LOG/python_quantise.log"
python3 software/training/test_train_on_fpga.py 2>&1 | tee "$LOG/python_train_on_fpga.log"
grep -q "^OK" "$LOG/python_train_on_fpga.log"
python3 software/training/test_training_server.py 2>&1 | tee "$LOG/python_training_server.log"
grep -q "^OK" "$LOG/python_training_server.log"

echo "========================================"
echo "ALL TRAINING (MODE B) TESTS PASSED"
echo "RTL suites: 2/2, generated files and Python tests: PASS"
echo "Logs: $LOG"
echo "========================================"
