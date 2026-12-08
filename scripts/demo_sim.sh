#!/usr/bin/env bash
# Mode A demo in simulation (no board needed): a new flower goes through the board's UART
# pins at 100 MHz / 115200 baud and the printed answer is checked against the Python model.
#
#   bash scripts/demo_sim.sh
set -euo pipefail
SUITE=demo
source "$(dirname "$0")/lib_sim.sh"

run_test tb_new_sample_demo \
    "NEW SAMPLE DEMO PASSED: the board says versicolor, same as the Python model"
