# Mode A dual-control interface

The physical-control build uses one unchanged `nn_inference_core` with `ENGINE=3`. All new logic runs on CLK100MHZ. CPU_RESETN asserts the reset synchronizer asynchronously and releases it synchronously.

## RTL boundary

- `board_controls` qualifies the 12-bit vector `{SW15, SW10, SW9:SW0}`. It exposes the last settled vector, an initial-ready level, a level indicating that the current synchronized vector is settled, and five single-clock press pulses ordered `{right, center, left, down, up}`. Each button must first qualify a release after reset.
- `inference_control` consumes the qualified switches and button pulses. Its PC ingress has a one-clock `pc_request` with `pc_inputs[31:0]` and `pc_engine[1:0]`. The transport presents only validated requests and holds `uart_idle` low until the transaction can be abandoned safely or its entire response has been sent. `pc_accept` and `pc_result_done` are one-clock acknowledgements. A nonzero `uart_error[7:0]` pulse records the transport error in the authoritative state. The controller locks new admissions whenever the active control source differs from the qualified request, with the exception of a PC request the transport already admitted at that boundary.
- The controller owns `accepted_inputs[31:0]`, `selected_engine[1:0]`, `board_active`, `board_requested`, `handoff_pending`, error state, and revisions. Feature 0 is the least significant byte of both accepted and frozen inputs. A run freezes `run_inputs[31:0]` and `run_engine[1:0]` before pulsing `core_start`. On `core_done` the controller captures the frozen operands and all result fields. LED0 is the controller's compute-busy flag, LED1 means current result and idle, LED2 means error, LED3–5 mirror the one-hot current class when idle, and LED15 means active Board Control.
- `result_present` remains set after a run until reset. `result_current` clears on changes to accepted operands or engine and is set by completion. It does not revive if a configuration is later restored. `config_revision` increments once per actual configuration change, `result_id` once per completion, and `state_revision` once per clock with an observable state change. These counters wrap modulo 2^32 and reset to zero. Display pages and previews are local UI state.
- `inference_display` takes a feature index, requested page, preview value and flag, accepted inputs, visible-result flag, full scores, and decision. It returns whether another chunk follows the current score page. The controller owns page navigation. The scanner receives a complete formatted frame and swaps it at a scan boundary.
- `inference_dual_uart` sits between the shared UART byte RX/TX and the state controller. It admits one frame at its first A5, remembers whether it may request a PC run, and dispatches classic inference, engine-select inference, snapshot reads, and configuration updates. A single serializer holds the response through the final stop bit. The original inference build still uses `nn_packet_controller`.

## Snapshot wire contract

Opcode `01` below reads state. Opcode `02` uses the same envelope and 60-byte response layout to apply a guarded edit without running inference. See the [approved update contract](inference-dual-input-update-proposal.md).

The existing A5 6B / 6B A5 and A5 6C / 6C A5 packets retain their layouts. The host sends one request and waits for the entire reply before starting the next. Bytes received during a reply or while waiting for a PC inference result are ignored. The FPGA sends a response only to a valid request. A control transition closes admission of new frames at the first recognized pending clock. An already admitted frame may finish, with a 100 ms inter-byte timeout from the first header byte and a 250 ms absolute deadline from that same byte. Repeated A5 bytes do not extend the absolute deadline. Admission reopens after the pending source applies. Valid status reads work in either source. Board saves and runs can proceed while an immutable status response is on the wire, except during an actual source transition.

| Field | Request | Response |
|---|---|---|
| Header | A5 6D | 6D A5 |
| Version | 01 | 01 |
| Opcode | 01 snapshot | Echo |
| Sequence | Unsigned 16-bit | Echo |
| Length | 00 | 3C, 60 bytes |
| Payload | Empty | Layout below |
| CRC | Unsigned 16-bit | Unsigned 16-bit |

Multibyte values are little-endian. CRC-16/CCITT-FALSE uses polynomial 0x1021, initial 0xFFFF, no reflection and final XOR 0x0000. It covers version through the last payload byte.

- ASCII `123456789` gives 0x29B1.
- Complete request for sequence 0x1234 is `A5 6D 01 01 34 12 00 9D B1`.
- Matching reset-state response starts `6D A5 01 01 34 12 3C`, followed by a 60-byte zero payload except offset 19 = 02 (Systolic) and followed by `1A 64`.

| Byte offset | Size | Field |
|---:|---:|---|
| 0 | 1 | Response status |
| 1 | 1 | Flags b0 board active, b1 handoff pending, b2 busy, b3 result present, b4 result current, b5 board requested. Bits 6–7 reserved zero |
| 2 | 1 | Last operation or transport error |
| 3–6 | 4 | State revision, uint32 |
| 7–10 | 4 | Configuration revision, uint32 |
| 11–14 | 4 | Result ID, uint32 |
| 15–18 | 4 | Accepted inputs, 4 × int8 |
| 19 | 1 | Selected engine, uint8 |
| 20–23 | 4 | Last run inputs, 4 × int8 |
| 24 | 1 | Last run engine, uint8 |
| 25–40 | 16 | Last run hidden values, 4 × int32 |
| 41–52 | 12 | Last run scores, 3 × int32 |
| 53 | 1 | Last run class, uint8 |
| 54–59 | 6 | Total, layer 1, layer 2 cycles, 3 × uint16 |

The request is 9 bytes for an empty payload. The response is 69 bytes, including 60 payload bytes. Status meanings are 0 OK, 1 unsupported version, 2 unsupported opcode, 3 invalid length, evaluated in that order after CRC validation. A status error uses the same fixed reply length with bytes 1–59 zero and echoes the request opcode and sequence. An error response requires a complete, CRC-valid bounded envelope. Even an unsupported length is consumed up to its advertised length and CRC, subject to the receive deadlines. A bad second header byte, framing, checksum or timeout abandons the frame and reports through a later valid snapshot. Other bytes while searching for A5 are ignored. Legacy requests rejected in Board Control get no reply, so legacy clients time out.

Status reads leave the last operation error alone. Error codes are 0 none, 1 invalid engine, 2 invalid example, 3 switches unsettled, 4 busy, 5 conflicting save/run, and 6 refused control source. Code 7 is retained as the former generic legacy UART error. The dual transport reports 8 framing, 9 checksum (CRC or legacy XOR), 10 timeout, and 11 malformed second header. A successful save or run clears an earlier controller error. CPU reset clears inputs, counters, score registers, validity, and errors, restores selected engine 2 and active source PC until switches qualify, and aborts transport.

An OK snapshot captures all fields on the same edge that validates the final CRC byte. If another register changes on that edge, the reply represents the complete state immediately before that change. Firmware can continue accepting physical edits and completing runs while the frozen reply is sent. For host integration, serialize requests through one serial owner, poll about every 100 ms, validate opcode, length, echoed sequence and CRC, and recover the state with a fresh snapshot after reconnect. Treat a missed inference reply as an uncertain outcome and read state before attempting another inference.

The pin-level simulation captured the following Sequential result from Board Control. The Python reference fixture independently supplies all 60 expected payload bytes.

| Fields | Decoded values |
|---|---|
| Status, flags, last error | 0, 0x39, 0 |
| State revision, configuration revision, result ID | 8, 5, 1 |
| Accepted and last-run inputs | `[-128, 127, -1, 1]` for each |
| Selected and last-run engines | 0 for each |
| Hidden values | `[39, 33, -32, 50]` |
| Scores | `[4524, -1084, -3394]` |
| Class | 0, Setosa |
| Total and per-layer cycles | `[198, 98, 98]` |

## Display convention

F1 through F4 show accepted features. In Board Control the editor marks a preview with the decimal point after the feature label. Save commits it and clears the mark. BTNR displays accepted values. Scores o1 through o3 use signed decimal. A full-width value whose sign and digits exceed the ordinary six-character field uses two consecutive pages. The high page displays `o1-21474` for the minimum int32, with the point after the index lit. The low page displays `o1L83648`. Keep five zero-padded digits in each chunk and concatenate their magnitudes. The high page uses a blank sign for nonnegative values. The C page displays class 0 Setosa, 1 Versicolor, or 2 Virginica. Unavailable results use dashes. Each decimal conversion takes 32 shift/add-3 steps and shares no logic with the core arithmetic.

The physical controls use 5 ms switch qualification and 10 ms button debounce at 100 MHz. SW15 high enables Board Control. SW10 low previews a signed input, and SW10 high previews an unsigned example index marked with E. BTNU and BTND select the feature to edit. BTNL saves the selected input or the four example inputs. BTNC runs the selected engine, and BTNR browses all eight pages independently of the edit selection. LED2 alerts the operator to an invalid board architecture even if a separate operation error is cleared.

## Verification and board handover

Run these from the repository root with Icarus Verilog, vvp, Python, and Bash available. The full regression also uses Node for the training browser checks.

```sh
python3 scripts/generate_nn_artifacts.py --check
python3 scripts/generate_iris_examples.py --check
bash scripts/run_dual_control_verification.sh
bash scripts/run_uart_snapshot_verification.sh
bash scripts/run_iverilog_regression.sh
```

The opcode 02 check used the same MSYS2 Bash and PowerShell environment as the [baseline record](inference-dual-baseline.md). The full regression passed 13 original RTL suites and all 70 original Python tests. The two physical control/display benches and the UART snapshot/update bench passed. Both generated artifact checks passed. Local logs are in `reports/verification/regression/20261208_163703`, `reports/verification/training/20261208_163932`, `reports/verification/inference_dual/20261208_163702`, and `reports/verification/uart_snapshot/20261208_163659`.

On the teammate's Vivado machine, build into the dedicated project directory.

```sh
vivado -mode batch -source scripts/create_project.tcl -tclargs inference_dual all
vivado -mode batch -source scripts/build_bitstream.tcl -tclargs inference_dual
```

Review utilization, setup and hold timing, unconstrained paths, reset and switch CDC, and I/O DRC under `build/inference_dual/reports`. Open the implemented design to review CDC and collect any reports beyond the bitstream script's defaults. With clean implementation reports, program `build/inference_dual/inference_dual_top.bit` and check board-only entry, all three examples, display readability, PC inference, and SW15 handoffs.

For a direct check with the legacy host, lower SW15 and run the following with the board's actual COM port.

```sh
python software/inference/run_inference.py --port COM5 --engine all 5.0 3.4 1.5 0.2
```

Expected Setosa scores for those measurements are `4118, -1324, -2736`. Read them from o1–o3 and verify that C shows 0 and LED3 is lit. Raise SW15 and repeat using stored example 0.

## Integrated application

Use Python from the repository root. Install pySerial where needed, then run against a board programmed with the updated `inference_dual` build.

```powershell
python -m pip install -r software/requirements.txt
python software/inference/nn_server.py --port COM5 --dual --poll-ms 100
```

Open `http://127.0.0.1:8000` and substitute the board's COM port for COM5. The browser starts by reading state even when the FPGA is disconnected. In PC Control, measurement or INT8 edits and engine selection update the board without running inference. Use **Run inference** to run the committed vector. **Play** remains the browser walkthrough. In Board Control the page monitors the accepted values and actual results and disables writes. A stale result remains visible with its label until a new inference completes. The live busy indicator samples the FPGA, so a short physical run can finish between polls.

Without `--port` the server opens the CPU walkthrough. Use `--port COM5` without `--dual` for the original inference build. Give the web server exclusive use of the selected port.

The serial worker validates the complete framed replies, owns all pySerial operations, and serves its cached state through `GET /state`. `POST /configuration` applies opcode 02. `POST /forward` keeps the existing legacy run formats. It supports a session generation and expected configuration revision for a browser run against the configuration it displayed.

Run the mock-serial and UI tests without a board.

```powershell
python -B -m unittest discover -s software/inference -v
node --test software/inference/test_web_sync.cjs
```

All 34 inference Python tests and three UI tests passed locally. The tests cover partial and invalid replies, timeout and reconnect after an uncertain write, a reset with revision rollback, and separate browser edit/run requests. On reconnect the server clears the last published snapshot and replaces it only after a validated reply. The protocol exposes hardware revisions but has no unique boot identifier, so an in-place reset that produces indistinguishable state cannot be identified by epoch alone.
