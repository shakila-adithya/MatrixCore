#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
STEP="${1:-}"
case "$STEP" in tx|rx|checksum|packet|timeout|timeout-full|consecutive|reset|recovery|random|regression) ;; *) echo "Usage: bash scripts/run_uart_verification.sh tx|rx|checksum|packet|timeout|timeout-full|consecutive|reset|recovery|random|regression" >&2; exit 2;; esac
for tool in iverilog vvp python3; do command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 2; }; done
mkdir -p build/iverilog reports/verification/uart
LOG=$(mktemp -d "reports/verification/uart/${STEP}_$(date +%Y%m%d_%H%M%S)_XXXXXX")
BUILD=$(mktemp -d "build/iverilog/uart_${STEP}_XXXXXX")
trap 'rc=$?; if (( rc != 0 )); then echo "FAILED (exit $rc); inspect $LOG" >&2; fi' EXIT
{ iverilog -V; vvp -V; python3 --version; } > "$LOG/tool_versions.log" 2>&1
run_test() {
    local top="$1" marker="$2" variant="${3:-}"
    local -a sources=(rtl/*.v "simulation/$top.sv") flags=()
    local label="$top"
    case "$top" in
        tb_uart_packet_advanced|tb_uart_timeout_advanced|tb_uart_consecutive_advanced|tb_uart_reset_advanced|tb_uart_recovery_advanced|tb_uart_random_advanced)
            sources+=(simulation/uart_verification_common.sv);;
    esac
    if [[ "$variant" == full ]]; then flags+=("-P${top}.FULL_CLOCK=1"); label="${top}_full"; fi
    echo "=== $label ==="
    iverilog -g2012 -Wall -s "$top" "${flags[@]}" -o "$BUILD/$label.vvp" "${sources[@]}" 2>&1 | tee "$LOG/${label}_compile.log"
    vvp "$BUILD/$label.vvp" 2>&1 | tee "$LOG/$label.log"
    grep -Fxq "$marker" "$LOG/$label.log"
    echo "PASS: $label"
}
run_step() {
    case "$1" in
        tx) run_test tb_uart_tx_advanced 'ALL UART TX ADVANCED TESTS PASSED: 512 byte frames, 2 reset recovery frames';;
        rx) run_test tb_uart_rx_advanced 'ALL UART RX ADVANCED TESTS PASSED: 528 valid frames, 4 framing errors, 2 false starts, 2 reset aborts';;
        checksum) run_test tb_uart_checksum_advanced 'ALL UART CHECKSUM TESTS PASSED: 16 rejected requests, 16 recovery responses';;
        packet) run_test tb_uart_packet_advanced 'ALL UART PACKET TESTS PASSED';;
        timeout) run_test tb_uart_timeout_advanced 'ALL UART TIMEOUT TESTS PASSED';;
        timeout-full) run_test tb_uart_timeout_advanced 'ALL UART TIMEOUT TESTS PASSED' full;;
        consecutive) run_test tb_uart_consecutive_advanced 'ALL UART CONSECUTIVE TESTS PASSED';;
        reset) run_test tb_uart_reset_advanced 'ALL UART RESET TESTS PASSED';;
        recovery) run_test tb_uart_recovery_advanced 'ALL UART RECOVERY TESTS PASSED';;
        random) run_test tb_uart_random_advanced 'ALL UART RANDOM TESTS PASSED';;
    esac
}
if [[ "$STEP" == regression ]]; then
    run_test tb_mac_pe 'MAC AND PE TESTS PASSED'
    run_test tb_matrix_engines 'ALL MATRIX ENGINE TESTS PASSED'
    run_test tb_matrixcore_uart 'UART INTEGRATION TEST PASSED'
    run_test tb_matrix_advanced 'ALL ADVANCED MATRIX TESTS PASSED: 63 completed jobs, 27 reset aborts'
    for s in tx rx checksum packet timeout consecutive reset recovery random; do run_step "$s"; done
    if [[ "${FULL_TIMEOUT:-0}" == 1 ]]; then run_step timeout-full; else echo 'NOTE: Full-clock timeout test not included; run timeout-full separately.'; fi
    python3 software/matrixcore_host.py --input software/example.json --relu 2>&1 | tee "$LOG/python_reference.log"
    grep -Fxq 'CPU reference: [[8, 6, 4, 0], [-1, 3, -2, 0], [2, 2, 3, -1], [2, -5, -4, 3]]' "$LOG/python_reference.log"
    grep -Fxq 'Host ReLU output: [[8, 6, 4, 0], [0, 3, 0, 0], [2, 2, 3, 0], [2, 0, 0, 3]]' "$LOG/python_reference.log"
    echo 'ALL UART VERIFICATION REGRESSION TESTS PASSED (13 RTL suites + Python sample; full-clock timeout optional)' | tee "$LOG/summary.log"
else
    run_step "$STEP"
    echo "PASS: $STEP" | tee "$LOG/summary.log"
fi
echo "Logs: $LOG"
