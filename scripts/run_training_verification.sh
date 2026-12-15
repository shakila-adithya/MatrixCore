#!/usr/bin/env bash
# Verifies the design, the network that trains itself on the chip: generated files, ReLU, bias
# and shift, the network core (all three engines, against the Python model), the board panel, the
# trainer core against the Python integer model (bit for bit), the board top through its UART pins,
# and the Python code.
#
#   bash scripts/run_training_verification.sh
set -euo pipefail

SUITE=training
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

run_test tb_board_panel \
    "ALL BOARD PANEL TESTS PASSED: 54 exact checks"

run_test tb_trainer_core \
    "ALL TRAINER CORE TESTS PASSED: 19 exact checks"

run_test tb_training_uart \
    "ALL TRAINING UART TESTS PASSED: 556 exact checks"

echo "Running Python tests"
python3 training/fpga_trainer_model/test_fixed_point_trainer.py 2>&1 | tee "$LOG/python_fixed_point_trainer.log"
grep -q "^OK" "$LOG/python_fixed_point_trainer.log"
python3 training/fpga_trainer_model/test_quantise_for_inference.py 2>&1 | tee "$LOG/python_quantise.log"
grep -q "^OK" "$LOG/python_quantise.log"
(cd software/inference && python3 test_run_inference.py) 2>&1 | tee "$LOG/python_run_inference.log"
grep -q "^OK" "$LOG/python_run_inference.log"
python3 software/training/test_train_on_fpga.py 2>&1 | tee "$LOG/python_train_on_fpga.log"
grep -q "^OK" "$LOG/python_train_on_fpga.log"
python3 software/training/test_training_server.py 2>&1 | tee "$LOG/python_training_server.log"
grep -q "^OK" "$LOG/python_training_server.log"

echo "========================================"
echo "ALL TESTS PASSED"
echo "RTL suites: 6/6, generated files and Python tests: PASS"
echo "Logs: $LOG"
echo "========================================"
