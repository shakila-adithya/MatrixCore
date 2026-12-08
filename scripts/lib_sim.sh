#!/usr/bin/env bash
# Shared helpers for the Icarus Verilog scripts. Source this file, do not run it.
#
# Provides:  BUILD, LOG, run_test <testbench> <expected last PASS line>
# Compiles every .v file under rtl/ (all subfolders) with the testbench.

cd "$(dirname "${BASH_SOURCE[0]}")/.."

for tool in iverilog vvp python3; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 2; }
done

SUITE="${SUITE:-regression}"
BUILD="build/iverilog"
LOG="reports/verification/${SUITE}/$(date +%Y%m%d_%H%M%S)"
mkdir -p "$BUILD" "$LOG"
{ iverilog -V; vvp -V; python3 --version; } > "$LOG/tool_versions.log" 2>&1

# All RTL, in a stable order. The generated vectors package must be compiled first.
rtl_sources() { find rtl -name '*.v' | sort; }

run_test() {
    local name="$1"
    local expected="$2"

    echo "========================================"
    echo "Running $name"
    echo "========================================"

    iverilog -g2012 -Wall \
        -s "$name" \
        -o "$BUILD/$name.vvp" \
        simulation/nn_vectors_pkg.sv \
        $(rtl_sources) \
        "simulation/$name.sv" \
        2>&1 | tee "$LOG/${name}_compile.log"

    vvp "$BUILD/$name.vvp" 2>&1 | tee "$LOG/${name}.log"

    grep -Fxq "$expected" "$LOG/${name}.log"
    echo "PASS: $name"
}
