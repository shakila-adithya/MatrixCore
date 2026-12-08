# MatrixCore final software integration audit

**Local verification passed on 8 December 2026.** Vivado, bitstream generation, physical UART and FPGA testing remain pending. This audit added only documentation. See the [hardware handover](inference-dual-hardware-handover.md) and [unchecked hardware checklists and report template](inference-dual-hardware-checklists.md).

## Repository integrity and full inventory

Remote [shakila-adithya/MatrixCore](https://github.com/shakila-adithya/MatrixCore), local branch `feature/board-control-sync`, HEAD `86102ebae009bb2e4bc8b5323159b72a2b3f77d2`. The locally recorded `origin/nn-demo` is at that same commit. The feature implementation and handover are in the working tree. The Git index is empty of changes.

Reviewed all six tracked diffs and all 24 files present as untracked at intake. The 24 new files totaled 3,448 lines before this documentation package. Use the inventory to include the complete working tree in any later handover.

| Modified tracked file | Added / removed lines | Purpose |
|---|---:|---|
| `scripts/create_project.tcl` | +17 / −4 | Separate dual project, source routing, constraints, and simulation top |
| `software/inference/nn_server.py` | +65 / −26 | Serial owner, dual API, and server startup options |
| `web/app.js` | +54 / −8 | Dual-mode integration into the existing walkthrough and controls |
| `web/index.html` | +34 / −1 | INT8, FPGA state and output fields, and Run Inference control |
| `web/loader.js` | +9 / −1 | Mode detection and conditional sync loading |
| `web/style.css` | +19 / −0 | Panel layout and visibility |
| **Total** | **+198 / −40** | |

| Directory | New files present at intake |
|---|---|
| `constraints/` | `nexys_a7_100t_dual.xdc` |
| `docs/` | `inference-dual-baseline.md`, `inference-dual-input-update-proposal.md`, `inference-dual-interface.md` |
| `rtl/inference_dual/` | `board_controls.v`, `inference_control.v`, `inference_display.v`, `inference_dual_top.v`, `inference_dual_uart.v`, `iris_examples_rom.v` |
| `scripts/` | `generate_iris_examples.py`, `run_dual_control_verification.sh`, `run_uart_snapshot_verification.sh` |
| `simulation/inference_dual/` | `iris_examples_vectors.svh`, `snapshot_reference.py`, `snapshot_vectors.svh`, `tb_inference_dual_display.sv`, `tb_inference_dual_snapshot.sv`, `tb_inference_dual_top.sv` |
| `software/inference/` | `serial_session.py`, `snapshot_protocol.py`, `test_serial_sync.py`, `test_web_sync.cjs` |
| `web/` | `inference_sync.js` |

This audit added `inference-dual-final-audit.md`, `inference-dual-hardware-handover.md`, and `inference-dual-hardware-checklists.md` under `docs/`. The final inventory has **six modified tracked files and 27 untracked files**.

- Git diff and whitespace checks passed. The artifact scan found no build output, logs, Vivado project files, or caches among tracked or non-ignored untracked files. The example ROM and HDL test vectors are intentional generated source fixtures. Local simulation logs and binaries are ignored.
- The changed files contained no obvious credentials or API key literals. Review of COM and absolute path literals found documentation examples and historical workspace/tool paths only. The runtime port comes from `--port`. Source and web asset paths are repository-relative or resolved from the owning script.
- The baseline comparison found no differences in original inference, shared RTL, training RTL or software, original testbenches, original board XDC, trained artifacts, or training-specific browser code under the checked paths. Verified Git blob IDs are `c58f5d701bec821e9a639dce79fdf69210e822ad` for the model JSON, `ce89287f3eb4bfaebfb542bb15a98fe466d63ba7` for the weights ROM, and `02449cb58bfa8a42d6b2cd3dc702119e4946873a` for the original inference core. [Earlier preservation record](inference-dual-baseline.md)

## Software integration review

| Check | Evidence |
|---|---|
| Serial ownership and transaction ordering | Mode A HTTP handlers submit to a single worker. The worker opens and owns the port, processes one request at a time, and validates full replies. Snapshot and update replies use matched sequence and opcode. The legacy CLI is a separate client and is used with the server stopped. |
| Configuration does not run inference | The browser uses `POST /configuration` for committed INT8, centimetre draft, or architecture edits. Opcode 02 validates the expected revision and changes the FPGA configuration once. Its state-controller path is separate from core start. The independent **Run inference** control uses `POST /forward` with a revision and session guard. |
| Stale result preservation | Changing the configuration clears result freshness and preserves last-run inputs, selected engine for that run, scores, class, cycles, and result ID. The board hides stale predictions and the browser labels the retained record stale. Reapplying identical data preserves freshness and revision. |
| Board Control synchronization | The UI reads authoritative FPGA fields via `GET /state` without refresh. Board ownership disables browser writes. Serial preflight and the FPGA's commit-time guards protect source changes. Local tests checked signed byte and score edges, partial replies, CRC, late sequence handling, and the supported legacy packet formats. |
| Disconnect and recovery | The serial worker clears cached hardware state when it loses the link. The FPGA panel clears unavailable scores and class while disconnected. Reconnect fills the cache from a new validated snapshot. The mock timeout test showed a write could have succeeded even without its acknowledgement and confirmed the worker reads state without replaying the write. |
| Walkthrough and Mode B | Play and Next step remain available. The shared loader only activates synchronization when Mode A advertises it. Headless Chrome loaded the original training page with the dual panel hidden. The training core, training UART and Mode B Python suites passed again. |

## Commands and results

The local shell was PowerShell with MSYS2 Bash for the Icarus scripts. The two MSYS2 paths below describe this audit machine. Other machines can use Bash with Icarus, vvp, Python and Node available on PATH.

```powershell
$env:PATH='C:\msys64\ucrt64\bin;C:\msys64\usr\bin;' + $env:PATH
$env:PYTHONDONTWRITEBYTECODE='1'
& 'C:\msys64\usr\bin\bash.exe' scripts/run_iverilog_regression.sh
& 'C:\msys64\usr\bin\bash.exe' scripts/run_dual_control_verification.sh
& 'C:\msys64\usr\bin\bash.exe' scripts/run_uart_snapshot_verification.sh
python -B scripts/generate_nn_artifacts.py --check
python -B scripts/generate_iris_examples.py --check
python -B -m unittest discover -s software/inference -v
node --test software/inference/test_web_sync.cjs
git status --short --branch --untracked-files=all
git diff --cached --stat
git diff --numstat
git diff --check
git diff --exit-code 86102eb -- rtl/inference rtl/shared rtl/training simulation/inference simulation/shared simulation/training software/inference/nn_model.json software/inference/run_inference.py software/training training web/model.js web/train.js web/trainer_math.js constraints/nexys_a7_100t.xdc
$sources = @(rg --files rtl -g '*.v')
iverilog -g2005 -Wall -t null -s inference_dual_top @sources
```

| Check | Observed result |
|---|---|
| Full Icarus regression | Exit 0. 5 shared tests, 6 original inference suites, and 2 Mode B suites passed. The matrix-only Python reference and all 70 original Python tests passed. Mode B reported 19 core and 330 UART exact checks. Two existing Python HTTP cleanup ResourceWarnings were emitted without a test failure. Logs under `reports/verification/regression/20261208_171407`, `reports/verification/inference/20261208_171501`, and `reports/verification/training/20261208_171654`. |
| Dual-control verification | Exit 0. Board controls, display, and byte-for-byte legacy UART checks passed. Logs under `reports/verification/inference_dual/20261208_171441`. |
| Snapshot/update verification | Exit 0. Golden CRC, signed fields, atomic snapshots, opcode 02 accepts/rejections, no-op, and timeout recovery passed at the simulated UART pins. The PC-busy rejection was exercised by injecting busy state in simulation because a normal PC run owns the UART until its response finishes. Logs under `reports/verification/uart_snapshot/20261208_171440`. |
| Generated artifacts | Both standalone checks exited 0. Model and Iris example files matched their generators. |
| Inference Python | Exit 0. All 34 tests passed, including the 24 original inference Python tests counted in the full regression and 10 added codec, serial, and HTTP tests. |
| UI automation | Exit 0. All three Node UI tests passed. In a separate headless Chrome smoke test against a fake serial FPGA and real HTTP server, startup, configuration edits, explicit inference, live Board Control and disabled writes passed. The original Mode B training page also opened in headless Chrome against the CPU training server. |
| Static build and XDC | The dual top elaborated with Icarus in Verilog-2005 mode. A Tcl stub check verified the dual and original build routes, 57 unique configured pins, and the 10 ns clock. All 57 pin names and I/O standards matched the official master XDC. [Digilent master XDC](https://raw.githubusercontent.com/Digilent/digilent-xdc/master/Nexys-A7-100T-Master.xdc) |
| Git and artifacts | Git diff and preservation commands exited 0. New text files passed end-of-file and whitespace checks. The artifact and credential-literal scan reported no candidate files. |

## Known limitations and handover status

- The real serial driver, FPGA, board I/O, and timing have yet to be validated. The software tests used Icarus or a mock serial FPGA. The Tcl route check used stub Vivado commands.
- Hardware inference can finish between 100 ms polls. Observe the result ID and cycle counters when the busy indicator is too brief to see.
- The wire protocol has no unique boot identifier. Reconnect creates a new host session generation. A reset without link loss is detected when the state revision moves backwards, and an indistinguishable reset cannot be identified by revision alone.
- The server reconnects to the selected COM port. If Windows assigns a different port after reconnect, restart the server with the newly detected port. Use a recent browser for the frontend and keep the server on the local machine.
- The teammate still needs the approved working-tree copy, Vivado synthesis and implementation evidence, a generated/programmed bitstream, and recorded physical results in both modes. [Handover procedure](inference-dual-hardware-handover.md) · [Hardware verification report template](inference-dual-hardware-checklists.md#hardware-verification-report-template)
