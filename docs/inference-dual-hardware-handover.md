# MatrixCore Nexys A7-100T hardware handover

**Hardware status: pending.** Local Icarus simulation, Python mock-serial tests, and browser logic tests are development evidence. Record Vivado and board results in the [hardware checklists](inference-dual-hardware-checklists.md).

## Source to receive

Repository [shakila-adithya/MatrixCore](https://github.com/shakila-adithya/MatrixCore), branch `feature/board-control-sync`, baseline commit `86102ebae009bb2e4bc8b5323159b72a2b3f77d2`. The feature is in the local working tree at handover. Obtain an approved copy of the complete working tree, including the untracked source and documentation in the [audit inventory](inference-dual-final-audit.md). A clone or checkout of the baseline alone will be missing the implementation. Keep the current known-good Mode A and Mode B bitstreams available separately.

From the received repository root, check the branch and confirm these inputs.

| Source | Role |
|---|---|
| `rtl/inference_dual/*.v` | `inference_dual_top`, physical input qualification, state controller, display, UART, and generated Iris ROM |
| `rtl/inference/*.v` | Original Mode A core, generated weights, arithmetic helpers, and original inference top and packet controller retained in the repository |
| `rtl/shared/**/*.v` | Three matrix engines, MAC, and UART byte RX/TX |
| [Dedicated XDC](../constraints/nexys_a7_100t_dual.xdc) | Pin assignments and primary 100 MHz clock for the dual top |
| `scripts/create_project.tcl`, `scripts/build_bitstream.tcl`, `scripts/program_board.tcl` | Project creation, build, and volatile JTAG programming |
| `software/inference/`, `software/requirements.txt`, `web/` | Python server, legacy CLI, serial worker, snapshot protocol, dependencies, and UI |
| `simulation/inference_dual/` and `scripts/run_*verification.sh` | Simulation benches, generated fixtures, and local regression commands |

Use **Nexys A7-100T**, part `xc7a100tcsg324-1`, top `inference_dual_top`, generic `ENGINE=3`, and project folder `build/inference_dual`. The XDC uses E3 for `CLK100MHZ` with a **10.000 ns** period, C12 for active-low `CPU_RESETN`, C4/D4 for FPGA UART RX/TX, and `LVCMOS18` for T8/U8 (SW8/SW9). The other assigned signals use `LVCMOS33`. The seven-segment multiplexing uses the primary clock and enables. [Official Digilent master XDC](https://raw.githubusercontent.com/Digilent/digilent-xdc/master/Nexys-A7-100T-Master.xdc) · [Nexys A7 reference manual](https://digilent.com/reference/_media/reference/programmable-logic/nexys-a7/nexys-a7_rm.pdf)

## Vivado build and reports

On the teammate's machine, use a Vivado installation with Artix-7 device support and Vivado hardware cable drivers. Run from the received repository root in a terminal where `vivado` is available. [AMD cable driver setup](https://docs.amd.com/r/2024.2-English/ug973-vivado-release-notes-install-license/Install-Cable-Drivers)

```powershell
vivado -mode batch -source scripts/create_project.tcl -tclargs inference_dual all
vivado -mode batch -source scripts/build_bitstream.tcl -tclargs inference_dual
```

The first script creates `build/inference_dual/MatrixCore.xpr`. The second runs `synth_1` and then `impl_1` through `write_bitstream`. In the GUI, the equivalent is to open that project, run **Synthesis**, run **Implementation**, open the implemented design, then use **Generate Bitstream**. The batch script copies the output to `build/inference_dual/inference_dual_top.bit` and writes utilization, timing summary, and DRC reports under `build/inference_dual/reports/`. If the project already exists, review its source paths and timestamp or use a fresh copy of the working tree for a clean build.

In the GUI Tcl Console with the new project open, or in Vivado Tcl mode from the repository root, use the implemented design to collect full sign-off evidence. Use a checkout-relative report path as shown when starting Tcl from the root.

```tcl
open_project build/inference_dual/MatrixCore.xpr
open_run impl_1
set audit_dir [file normalize build/inference_dual/reports]
file mkdir $audit_dir
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $audit_dir timing_detailed.rpt]
check_timing -verbose -file [file join $audit_dir check_timing.rpt]
report_cdc -details -file [file join $audit_dir cdc.rpt]
report_utilization -hierarchical -file [file join $audit_dir utilization_hierarchical.rpt]
report_drc -file [file join $audit_dir drc_signoff.rpt]
report_io -file [file join $audit_dir io.rpt]
```

Check setup and hold separately, including WNS, TNS, WHS and THS. Require nonnegative setup and hold slack, zero corresponding negative slack totals, and a reason for every unconstrained path and CDC warning. Inspect the external UART RX, switch, button, and reset synchronizers explicitly in the implemented design. Vivado's CDC report only covers I/O paths with I/O delay constraints, so an empty report does not verify these asynchronous inputs. Check the I/O report against the dedicated XDC, including bank voltage, and review all DRC errors and critical warnings before programming. The file's existence alone does not establish timing closure. [AMD timing summary reference](https://docs.amd.com/r/en-US/ug835-vivado-tcl-commands/report_timing_summary) · [AMD CDC report reference](https://docs.amd.com/r/en-US/ug835-vivado-tcl-commands/report_cdc)

## Program the FPGA and identify the COM port

1. Connect the powered board at J6 with a USB data cable and open Vivado Hardware Manager. Confirm the target device is the intended XC7A100T. If using the batch programmer, connect only the intended target since the script selects the first matching device.
2. Program through JTAG after reviewing the reports. This changes the currently loaded FPGA image. The command below uses volatile programming. Press CPU RESET after programming and confirm the FPGA is ready.

```powershell
vivado -mode batch -source scripts/program_board.tcl -tclargs build/inference_dual/inference_dual_top.bit
```

3. On Windows, look in **Device Manager → Ports (COM & LPT)** and reconnect the board to identify the port that appears. The FTDI FT2232HQ bridge also handles JTAG, so seeing JTAG alone does not establish that the UART COM port is available. Install the official FTDI Virtual COM Port driver if Windows has no usable UART port. Check Vivado's cable drivers separately if Hardware Manager cannot see JTAG. [Nexys A7 USB-UART bridge](https://digilent.com/reference/programmable-logic/nexys-a7/reference-manual#usb-uart_bridge_serial_port) · [Official FTDI VCP drivers](https://ftdichip.com/drivers/vcp-drivers/)
4. Install project dependencies and list ports from the repository root. Close serial monitors and other applications that own the selected port. The UART is **115200 baud, 8-N-1**.

```powershell
python -m pip install -r software/requirements.txt
python software/inference/run_inference.py --list-ports
```

## Launch the dual-control application

Enter the COM port discovered above. Start one server. Open `http://127.0.0.1:8000` in a current browser. Leave the Python server running during the integration tests.

```powershell
$matrixCorePort = Read-Host 'Nexys A7 UART COM port'
python software/inference/nn_server.py --port $matrixCorePort --dual --poll-ms 100
```

The page starts by reading state. **Play** and **Next step** are the browser walkthrough. **Run inference** sends the actual FPGA command. The centimetre controls are a PC draft and the **Quantized inputs (INT8)** are signed FPGA inputs. In the same session, use HTTP to inspect state without opening the COM port a second time.

```powershell
$matrixCoreUrl = 'http://127.0.0.1:8000'
Invoke-RestMethod "$matrixCoreUrl/mode"
Invoke-RestMethod "$matrixCoreUrl/state" | ConvertTo-Json -Depth 6
```

## Physical controls

| Control | Behavior |
|---|---|
| SW15 | 0 PC Control. 1 Board Control. LED15 shows active ownership |
| SW10 | 0 manual INT8 input. 1 stored Iris example |
| SW7:SW0 | In manual mode, a two's-complement byte. In example mode, unsigned index 0, 1, or 2 |
| SW9:SW8 | 00 Sequential, 01 Broadcast Parallel, 10 Systolic, 11 reserved |
| BTNU / BTND | Go to the next / previous feature to edit |
| BTNL | Save the previewed input, or load all four inputs for the selected example |
| BTNC | Run the committed inputs and selected engine in Board Control |
| BTNR | Browse F1–F4, o1–o3, C. Large signed scores use successive high and low chunks |
| CPU RESET | Clears software-visible FPGA state and requalifies the controls |
| LED0 / LED1 / LED2 | Compute busy / current result / error |
| LED3 / LED4 / LED5 | Setosa / Versicolor / Virginica, one-hot for an idle current result |

F1–F4 are sepal length, sepal width, petal length, and petal width. A dot marks a preview. After BTNL, the saved value remains on the page without the dot. o1–o3 follow class order and show signed scores. After a run, C shows class 0, 1, or 2. Stale or unavailable results appear as dashes on the board. For a split score, the high page has a dot after the index and the low page has L. Concatenate the two five-digit magnitudes and use the sign on the high page.

## PC Control and opcode 02

1. Set SW15 low and wait for **FPGA connected** and **PC Control**. Select the Setosa preset and then **Run inference**. Record the class, all three scores, engine, cycle counts, and result ID. BTNR should show the committed inputs and results.
2. Edit one INT8 field, leave focus to apply it, and change the engine. The four accepted values and architecture should update on the UI, and BTNR should show the new input on the board. Each actual change advances the configuration revision. The old result remains in the snapshot with the same ID, scores, class, and cycles, but the UI labels it stale. LED1 and the class LEDs go off. Urgent or short busy pulses are expected only around actual inference.
3. Use **Run inference**. The next accepted result increments result ID once and becomes current. Reapply the same configuration and verify the configuration revision and result freshness stay unchanged.
4. For an explicit opcode 02 check, run the following in a second terminal while the server owns the port. Start from the Setosa result in step 1, with a different current configuration than the values in this request. The success reply publishes the post-commit state.

```powershell
$matrixCoreUrl = 'http://127.0.0.1:8000'
$matrixCoreBefore = Invoke-RestMethod "$matrixCoreUrl/state"
$matrixCoreEdit = @{
    inputs = @(-128, 127, -1, 1)
    engine = 1
    revision = $matrixCoreBefore.snapshot.config_revision
    generation = $matrixCoreBefore.generation
} | ConvertTo-Json -Compress
$matrixCoreAfter = Invoke-RestMethod "$matrixCoreUrl/configuration" -Method Post -ContentType 'application/json' -Body $matrixCoreEdit
$matrixCoreAfter.snapshot | ConvertTo-Json -Depth 6
```

Compare `$matrixCoreBefore.snapshot` and `$matrixCoreAfter.snapshot`. Confirm `inputs` and `engine` changed, `config_revision` advanced by one, and `result_current` cleared while `result_id`, `result_inputs`, `result_engine`, scores, class, and cycle fields stayed the same. Reusing the old revision should return HTTP 409 and leave accepted configuration unchanged. With SW15 high a UI write is disabled and a direct API write is refused. Firmware pin-level tests cover framed rejection statuses and CRC cases that the server blocks before transmission. A transport timeout leaves the outcome uncertain until the next valid snapshot. [Opcode 02 bytes and statuses](inference-dual-input-update-proposal.md)

For a separate byte-protocol compatibility smoke test, stop the web server, leave SW15 low, and run these commands with the same detected COM port. The first uses the classic request. The second uses the engine-select request once per engine.

```powershell
python software/inference/run_inference.py --port $matrixCorePort 5.0 3.4 1.5 0.2
python software/inference/run_inference.py --port $matrixCorePort --engine all 5.0 3.4 1.5 0.2
```

## Board Control and snapshot synchronization

1. Set SW15 high. The page should show Board Control, with measurement, engine, INT8 and run controls disabled. Enter signed manual endpoints using SW10 low. Use `80` for −128, `7F` for 127, and `FF` for −1. Select a feature with BTNU/BTND and press BTNL. Check the saved value on the display and in the live UI without refreshing. Try editing all four features in turn. Preview changes alone should leave the committed inputs and revision unchanged.
2. Use SW10 high, each SW7:SW0 index below, and BTNL. Press BTNC after selecting one of the three engines. Check the class display, LED, and actual scores against the table. Repeat all three examples across all three engine settings.
3. Stop the server or close the host connection while the board remains powered. Make edits and run an example from the board. Restart the server and reopen the UI to confirm the first snapshot restores the latest inputs, result, source, and engine without an extra run. For a live disconnect test, keep the browser open, unplug and reattach the USB data connection while maintaining independent board power. If J6 provides all power, use a server stop/restart to test uninterrupted standalone operation and record unplug/replug separately as a power-cycle test. Verify disconnected results clear before the next valid snapshot is shown.
4. Change SW15 during activity and check the page reflects the eventual handoff. The FPGA finishes an admitted response through its last stop bit. Partial input frames have a 100 ms inter-byte timeout and 250 ms absolute receive deadline. With the link up, repeated snapshots should leave result ID unchanged between real runs and should not prevent BTNL/BTNC activity. Compare decoded `GET /state` with the display and LEDs.

| Example index | Four committed INT8 values | Scores o1, o2, o3 | Class and LED |
|---:|---|---|---|
| 0 | `[-33, 25, -41, -42]` | `[4118, -1324, -2736]` | C0 Setosa, LED3 |
| 1 | `[1, -18, 10, 4]` | `[-1208, 2406, -1203]` | C1 Versicolor, LED4 |
| 2 | `[24, -4, 31, 34]` | `[-2880, -958, 3071]` | C2 Virginica, LED5 |

The integer reference gives identical scores on all engines. Expected total/L1/L2 cycles are `198/98/98` Sequential, `18/8/8` Parallel, and `30/14/14` Systolic. A run can finish between 100 ms snapshots, so use result ID and cycle counts to verify completion. Brief LED0 activity may be too fast to see. [Reference fixtures](../simulation/inference_dual/iris_examples_vectors.svh) · [Host cycle constants](../software/inference/run_inference.py)

## Troubleshooting

| Symptom | Check |
|---|---|
| Project sources missing | Check that the handover includes the untracked additions and that Vivado opened the received tree. The original commit alone has no dual top. |
| Board unseen in Vivado | Check power, J6 data cable, cable drivers, and the intended device in Hardware Manager. |
| JTAG appears but Windows shows no serial COM port | Inspect Device Manager and the FTDI VCP driver. Reconnect and compare port lists. |
| COM access denied | Close the CLI, terminal, or second server that already owns the port. |
| FPGA disconnected or CRC/timeout errors | Verify the actual COM number, the updated dual bitstream, and 115200 8-N-1. If the COM number changes on reconnection, restart with the new port. Wait for a fresh snapshot after an uncertain write. |
| Browser panel absent | Use the inference server with `--dual` and verify `/mode` shows `sync: true`. Reload after a server-profile change. |
| Opcode 02 unsupported | Check the programmed bitstream revision. Earlier snapshot-only builds still support opcode 01. |
| Update refused or stale | Check SW15, handoff, the selected engine, and the latest configuration revision. Read state again and apply the intended edit. |
| Wrong input or example | Check SW10, bit order SW7 through SW0, and whether BTNL committed the preview. For examples only indices 0–2 are valid. |
| LEDs show an error | Check reserved engine 11, invalid example selection, switch settling, and the last error displayed on the page. |
| Class or scores disagree | Compare committed INT8 values, the last-run engine and inputs, and result freshness before changing any design files. Keep the mismatch in the report. |

For Mode B preservation use its separately approved bitstream and original training server after the dual-control tests. Avoid sharing the serial port between the two servers. See the [original Mode B instructions](../README.md) and record the result independently. The [hardware verification report template](inference-dual-hardware-checklists.md#hardware-verification-report-template) lists the required evidence.
