# MatrixCore

MatrixCore is an FPGA project that runs a small neural network in hardware on the Digilent Nexys A7-100T. It is built on three interchangeable 4×4 matrix-multiplication engines, because every layer of a neural network is a matrix multiplication followed by an activation.

The demo question is **"Should I take an umbrella?"** Four weather readings go in. The FPGA multiplies them through two layers with a ReLU in between and answers with two scores and a decision. A Python program talks to the board over USB-UART, and an animated web page shows what is happening.

## How the network runs on the board

```mermaid
flowchart LR
    PC["PC: Python or browser"] -->|"4 inputs over USB-UART"| RX["uart_rx"]
    RX --> CTL["nn_packet_controller"]
    CTL --> CORE["nn_inference_core"]
    CORE --> CTL
    CTL --> TX["uart_tx"]
    TX -->|"hidden values, scores, decision"| PC

    subgraph CORE_BOX["Inside nn_inference_core"]
        direction LR
        L1["matrix engine<br/>W1 x inputs"] --> R["relu_clamp"] --> L2["matrix engine<br/>W2 x hidden"]
    end
```

The two layers share **one** matrix engine, which is started twice: first with the layer 1 weights, then with the layer 2 weights. Between the runs, four `relu_clamp` blocks turn each negative value into 0 and limit the rest to 127 so they fit the engine's 8-bit inputs. The weights are constants built into the design.

```
inputs (4 x int8) --> W1 x --> hidden (4 x int32) --> ReLU + clamp --> W2 x --> scores (2 x int32) --> decision
```

A vector is passed to the engine as column 0 of a 4×4 matrix, so one layer is exactly one 4×4 job. Layer 2 only needs two outputs, so its other two weight rows are zero padding.

### Matrix engines

| Engine | How it works | Design choice |
| --- | --- | --- |
| **Sequential** (`ENGINE=0`) | Reuses one multiply-accumulate unit across all output cells. | Shares arithmetic hardware and spends more cycles. |
| **Parallel** (`ENGINE=1`) | Gives each output cell its own multiply-accumulate unit and broadcasts the row and column values each cycle. | Computes all output cells at once. |
| **Systolic** (`ENGINE=2`) | Passes input values between neighbouring processing elements in a timed sequence. | Uses local connections and reuses values as they travel through the array. |

All three give identical results. The `ENGINE` parameter of `neuralcore_top` selects one for a build (default: systolic).

## UART protocol

The board listens at 115,200 baud, 8N1.

| | Bytes | Content |
| --- | --- | --- |
| **Request** | 7 | `A5 6B`, four signed 8-bit inputs, XOR checksum of the four inputs |
| **Response** | 28 | `6B A5`, then 4 hidden values (signed 32-bit little-endian, before ReLU), 2 scores (signed 32-bit little-endian), 1 decision byte, XOR checksum of those 25 payload bytes |

The decision is 1 when score 1 is higher than score 0, otherwise 0. Bad requests get no answer. A wrong checksum, a framing error or a pause longer than 0.1 s inside a request lights the error LED and the board waits for a new header.

LEDs: `LED[0]` busy, `LED[1]` last request succeeded, `LED[2]` last request failed.

## Repository guide

| Location | What you'll find |
| --- | --- |
| [rtl/top/](rtl/top/) | `neuralcore_top.v`, the board top level |
| [rtl/nn/](rtl/nn/) | The network: `nn_inference_core`, `nn_packet_controller`, `relu_clamp`, and the generated `nn_weights_rom` |
| [rtl/engines/](rtl/engines/) | `matrix_engine` (picks one engine by `ENGINE`), with one folder per engine: `sequential/`, `parallel/`, and `systolic/` (the multiplier plus its `systolic_array`, `processing_element` and `input_skewing`) |
| [rtl/arith/](rtl/arith/) | `mac_unit`, the multiply-accumulate cell |
| [rtl/uart/](rtl/uart/) | `uart_rx` and `uart_tx` |
| [simulation/](simulation/) | SystemVerilog testbenches and a software reference model of the network |
| [software/](software/) | Python host, the demo server, and `nn_weights.json` (the weights) |
| [web/](web/) | The animated demo page |
| [scripts/](scripts/) and [constraints/](constraints/) | Build and test scripts, plus board pin and clock constraints |

## Weights

`software/nn_weights.json` is the single source of truth. After editing it, regenerate the Verilog constants:

```bash
python scripts/generate_nn_weights.py
```

This writes `rtl/nn/nn_weights_rom.v`. The test run fails if that file is out of date. Weights are signed 8-bit integers. The demo page keeps its own copy in `web/app.js`, and its badge shows a mismatch if the two differ.

## Run it

**Without the board.** The Python model computes exactly what the hardware does:

```bash
python software/neuralcore_host.py 3 2 -1 1        # four inputs in -128..127
python software/nn_server.py                       # demo page at http://localhost:8000
```

**On the board.**

1. Create the Vivado project (Artix-7 device support installed): `vivado -mode batch -source scripts/create_project.tcl -tclargs systolic` (or `sequential`, `parallel`). The project goes in `build/<engine>/` with `neuralcore_top` as the top.
2. Build and program the bitstream, then press the board's reset button.
3. Install the serial dependency: `python -m pip install -r software/requirements.txt`.
4. Find the board's COM port, then run:

```bash
python software/neuralcore_host.py 3 2 -1 1 --port COM5
python software/nn_server.py --port COM5
```

The demo page has an **Engine** switch (Sequential, Parallel, Systolic) that changes how the multiplication is animated and shows that engine's cycle count per layer: 96, 6 and 12. It is a visual explanation only, and it does not change what the board runs. The board is built with one engine, chosen at project creation.

The host checks every answer against the CPU model. In the web page, a badge next to the title shows "computed on FPGA (full network)" and whether the numbers match the browser's own calculation.

## Test

From Bash with Icarus Verilog and Python 3 installed:

```bash
bash scripts/run_iverilog_regression.sh    # everything
bash scripts/run_nn_verification.sh        # only the neural network suites
```

| Suite | What it checks |
| --- | --- |
| `tb_mac_pe`, `tb_matrix_engines`, `tb_matrix_advanced` | The MAC, processing element and all three engines |
| `tb_uart_rx_advanced`, `tb_uart_tx_advanced` | The UART blocks |
| `tb_relu_clamp` | ReLU and clamp, including the int32 extremes |
| `tb_nn_inference_core` | The whole network against a software model, for all three engines: every input combination from −4 to 4 plus random full-range inputs |
| `tb_neuralcore_uart` | The board top through its UART pins: valid requests, bad checksum, junk before the header, timeout, reset mid-answer, back-to-back requests |
| `test_neuralcore_host.py` | The Python model and packet code |

The Vivado build and the real board are not covered by these scripts.

## Matrix-only host

`software/matrixcore_host.py` is the earlier standalone tool for plain 4×4 matrix multiplication with a CPU reference. It does not talk to the current board design, which now runs the network. Run it on the CPU with `python software/matrixcore_host.py --input software/example.json`.
