# MatrixCore physical verification checklists

Every box is pending. Mark a box only after reviewing the teammate's Vivado report or observing the physical test. Use **Pass**, **Fail**, **Blocked**, or **Not run** in the report and attach evidence. The [hardware handover](inference-dual-hardware-handover.md) provides exact commands, settings, and expected Iris results.

## FPGA synthesis

- [ ] Confirm the received feature working tree, baseline revision, Vivado version, and Artix-7 device support.
- [ ] Create `inference_dual` with part `xc7a100tcsg324-1`, top `inference_dual_top`, and `ENGINE=3`.
- [ ] Verify the dual-control, inference, and shared source sets, with the dedicated XDC loaded.
- [ ] Complete `synth_1`. Save the synthesis log and review any warnings about inferred logic, missing modules, or ports.

## Resource utilization

- [ ] Record used, available, and percentage for LUTs, FFs, DSPs, block RAM, IOBs, and clock buffers.
- [ ] Review hierarchical utilization for all three engines, inference core, display, and UART.
- [ ] Compare resource use with the device limits and explain unexpected differences from the original all-engine design.

## Timing closure and CDC

- [ ] Verify 100 MHz clock on E3 with a 10.000 ns period and record all reported clocks.
- [ ] Record post-route WNS, TNS, WHS, and THS. Confirm setup and hold closure.
- [ ] Review unconstrained paths and timing exceptions. Document each intentional asynchronous boundary and explain any remaining path.
- [ ] Review CDC and reset synchronization for UART RX, switches, buttons, and CPU RESET. Record any warning and its disposition.
- [ ] Save detailed timing, check-timing, and CDC reports.

## DRC and I/O

- [ ] Run implementation DRC. Record counts, investigate critical findings, and document each disposition.
- [ ] Check package pins, port directions, and I/O standards against the dual XDC and the official master XDC.
- [ ] Verify SW8/SW9 use `LVCMOS18`, with the other assigned control/display/clock/UART signals using `LVCMOS33`.
- [ ] Check UART signal direction and active levels for reset, buttons, LEDs, anodes, and cathodes.

## Bitstream generation and programming

- [ ] Complete placement and routing. Identify the exact implementation run used for the bitstream.
- [ ] Generate `build/inference_dual/inference_dual_top.bit`, record its size and SHA-256, and attach run status.
- [ ] Identify the intended XC7A100T in Hardware Manager and program it through JTAG.
- [ ] Check programming status, then press CPU RESET and verify startup behavior.

## Physical input controls

- [ ] Check SW15 in both positions and confirm LED15 indicates the active source.
- [ ] Enter all four signed INT8 features independently. Verify −128, 127, and −1, and confirm preview is committed only with BTNL.
- [ ] Check feature selection, wrap, debounce, originally held buttons after reset, and a held press without repeats.
- [ ] Load examples 0–2 and verify an invalid index leaves committed inputs unchanged.
- [ ] Check valid engine settings and reserved 11 handling. Verify Board Control accepts BTNC.

## Seven-segment display and LEDs

- [ ] Browse F1–F4, o1–o3, and C with BTNR. Check preview dot, stored value, signed score, and class rendering.
- [ ] Verify multiplexing, digit order, legibility, and absence of visible ghosting.
- [ ] Verify stale display dashes and clearing of LED1 and prediction LEDs after an edit.
- [ ] Verify LED3–LED5 are one-hot for each current class. Use the snapshot counters to corroborate the short busy interval.
- [ ] Record that full INT32 split pages are covered by the local display bench. If any reachable physical score needs two chunks, record that board observation separately.

## UART communication

- [ ] Record USB bridge, VCP driver, detected COM port, and 115200 8-N-1 settings.
- [ ] Confirm one application owns the port.
- [ ] Read a snapshot in both modes and confirm the program reports a connected FPGA.
- [ ] With the web server stopped, verify compatible classic and engine-select requests in PC Control using the legacy CLI. Restart the server for integration tests.
- [ ] Verify reconnect, CPU RESET recovery, transaction ordering during SW15 handoff, and physical operation with no host session.

## PC-to-FPGA synchronization

- [ ] In PC Control edit both INT8 and centimetre inputs in separate trials. Confirm board pages reflect the committed inputs.
- [ ] Change the engine and verify the hardware's selected engine via snapshot.
- [ ] Confirm opcode 02 acknowledgement returns the expected configuration and increments revision for an actual change.
- [ ] Confirm the previous result ID, scores, class, and cycles are preserved and stale after an edit. Check that an identical edit preserves freshness.
- [ ] Verify that a stale revision and a Board Control write are refused. Confirm explicit Run alone creates the next completed result.

## FPGA-to-PC synchronization

- [ ] Save each manual feature in Board Control and observe automatic UI updates without refreshing.
- [ ] Load a stored example and check all four committed values update together.
- [ ] Verify Board Control disables PC mutation and that physical BTNC results appear in the browser.
- [ ] Confirm stale/valid/unavailable states make sense on both views.
- [ ] Disconnect during polling, check the UI clears hardware data, and confirm reconnect publishes a fresh snapshot.
- [ ] With the board still powered, perform edits and runs without a host and verify the latest state after a new connection.

## Inference results

- [ ] Verify all nine stored Iris example and engine combinations against the handover table.
- [ ] Compare signed scores, class, prediction LED, result ID, last-run inputs, engine, and total/L1/L2 cycle counts.
- [ ] Confirm a PC run and a physical run of the same inputs agree.
- [ ] Save a device observation, a decoded snapshot or UI capture, and the expected vector for each failure.

## Mode B preservation

- [ ] Confirm the Mode B source tree and original training XDC are unchanged from the baseline.
- [ ] Identify and preserve the separate Mode B build or known-good training bitstream.
- [ ] After concluding the dual-control tests, verify the original training server and Mode B hardware workflow separately with the designated training image. Record measured behavior.
- [ ] Check the training view opens with its original controls and complete a training/classify smoke test.
- [ ] Return the board to the image agreed with the project owner and record its bitstream hash.

## Hardware verification report template

| Field | Entry |
|---|---|
| Tester and date/time | |
| Repository, branch, baseline | |
| Working-tree handover identifying info | |
| Host OS, Vivado version, board model/revision | |
| FPGA part, top, generic, XDC | |
| USB cable and VCP provider/version, COM port | |
| Bitstream path, size, SHA-256 | |
| Synthesis and implementation status | Not run |
| LUT, FF, DSP, BRAM, IOB and clock resource use | |
| WNS, TNS, WHS, THS, unconstrained paths | |
| CDC and DRC count / disposition | |
| Evidence folder with Vivado reports, UI captures, snapshots, and board observations | |
| Remaining issues, owner and next action | |
| Hardware sign-off | Pending |

Copy the row structure below for all tests. Keep raw snapshots and failing data in the evidence folder.

| Checklist or vector | Expected result | Observed result | Status | Evidence filename |
|---|---|---|---|---|
| | | | Not run | |
