# MatrixCore

MatrixCore is an FPGA project that runs a small neural network in hardware on the Digilent Nexys A7-100T. It is built on three interchangeable 4×4 matrix-multiplication engines, because every layer of a neural network is a matrix multiplication followed by an activation.

The task is **classifying iris flowers**. Four measurements go in (sepal length, sepal width, petal length, petal width, in cm). The FPGA runs a trained network and answers with the species: setosa, versicolor or virginica. The network was trained on the classic 150-flower iris data set (see [training/](training/)), then converted to 8-bit integers. A Python program talks to the board over USB-UART, and an animated web page shows what is happening.

Measured accuracy of the integer network (the one the hardware computes): **96.7%** (29 of 30) on flowers held out of training, **95.3%** in 5-fold cross-validation. With only 30 test flowers, one flower is 3.3 points, so treat these as roughly 95%.

## How the network runs on the board

```mermaid
flowchart LR
    PC["PC: Python or browser"] -->|"4 inputs over USB-UART"| RX["uart_rx"]
    RX --> CTL["nn_packet_controller"]
    CTL --> CORE["nn_inference_core"]
    CORE --> CTL
    CTL --> TX["uart_tx"]
    TX -->|"hidden values, scores, species"| PC

    subgraph CORE_BOX["Inside nn_inference_core"]
        direction LR
        L1["matrix engine<br/>W1 x inputs"] --> B1["bias_shift"] --> R["relu_clamp"] --> L2["matrix engine<br/>W2 x hidden"] --> B2["add bias, argmax"]
    end
```

The two layers share **one** matrix engine, which is started twice: first with the layer 1 weights, then with the layer 2 weights. After layer 1, `bias_shift` adds each neuron's bias and shifts right (a division by a power of two that brings the sums back to small numbers), then `relu_clamp` turns negatives into 0 and limits the rest to 127. After layer 2 the biases are added and the largest of the three scores picks the species (ties go to the lowest index). The weights, biases and shift are constants built into the design.

```
inputs (4 x int8) --> W1 x --> + bias1, >> 7 --> ReLU + clamp --> W2 x --> + bias2 --> scores (3 x int32) --> argmax --> species
```

A vector is passed to the engine as column 0 of a 4×4 matrix, so one layer is exactly one 4×4 job. Layer 2 only needs three outputs, so its fourth weight row is zero padding.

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
| **Response** | 32 | `6B A5`, then 4 hidden values (signed 32-bit little-endian, after bias and shift, before ReLU), 3 scores (signed 32-bit little-endian), 1 species byte (0 setosa, 1 versicolor, 2 virginica), XOR checksum of those 29 payload bytes |

The inputs are the measurements converted to int8: `round((value - mean) / std * 32)`, clamped to -128..127 (the mean and std are in `software/nn_model.json`). Bad requests get no answer. A wrong checksum, a framing error or a pause longer than 0.1 s inside a request lights the error LED and the board waits for a new header.

LEDs: `LED[0]` busy, `LED[1]` last request succeeded, `LED[2]` last request failed.

## Repository guide

| Location | What you'll find |
| --- | --- |
| [rtl/top/](rtl/top/) | `neuralcore_top.v`, the board top level |
| [rtl/nn/](rtl/nn/) | The network: `nn_inference_core`, `nn_packet_controller`, `relu_clamp`, `bias_shift`, and the generated `nn_weights_rom` |
| [rtl/engines/](rtl/engines/) | `matrix_engine` (picks one engine by `ENGINE`), with one folder per engine: `sequential/`, `parallel/`, and `systolic/` (the multiplier plus its `systolic_array`, `processing_element` and `input_skewing`) |
| [rtl/arith/](rtl/arith/) | `mac_unit`, the multiply-accumulate cell |
| [rtl/uart/](rtl/uart/) | `uart_rx` and `uart_tx` |
| [simulation/](simulation/) | SystemVerilog testbenches and `nn_vectors_pkg.sv` (generated test vectors from the Python model) |
| [software/](software/) | Python host, the demo server, and `nn_model.json` (the trained model) |
| [training/](training/) | The iris data and the trainer that produces `nn_model.json` |
| [web/](web/) | The animated demo page |
| [scripts/](scripts/) and [constraints/](constraints/) | Build and test scripts, plus board pin and clock constraints |

## Training and the model file

`training/train.py` trains the network (Python standard library only), converts it to integers and writes `software/nn_model.json`, which is the single source of truth: weights, biases, shift, input scaling, class names and the measured accuracy.

```bash
python training/train.py                           # retrain, prints accuracy and writes the model
python scripts/generate_nn_artifacts.py            # regenerate the Verilog ROM, web/model.js and the test vectors
```

The generator writes `rtl/nn/nn_weights_rom.v`, `web/model.js` and `simulation/nn_vectors_pkg.sv`. The test run fails (`--check`) if any of them is out of date, so the Python model, the hardware and the web page cannot drift apart.

## Run it

**Without the board.** The Python model computes exactly what the hardware does:

```bash
python software/neuralcore_host.py 5.9 2.8 4.3 1.3   # four measurements in cm
python software/nn_server.py                       # demo page at http://localhost:8000
```

**On the board.**

1. Create the Vivado project (Artix-7 device support installed): `vivado -mode batch -source scripts/create_project.tcl -tclargs systolic` (or `sequential`, `parallel`). The project goes in `build/<engine>/` with `neuralcore_top` as the top.
2. Build and program the bitstream, then press the board's reset button.
3. Install the serial dependency: `python -m pip install -r software/requirements.txt`.
4. Find the board's COM port, then run:

```bash
python software/neuralcore_host.py 5.9 2.8 4.3 1.3 --port COM5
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
| `tb_bias_shift` | Bias and arithmetic shift against exact integer division, including negatives and extremes |
| `tb_nn_inference_core` | The whole network against the Python integer model, for all three engines: all 150 flowers, extreme values and 300 random inputs, and inputs where two scores tie, hidden values, scores and species compared exactly |
| `tb_neuralcore_uart` | The board top through its UART pins: valid requests, bad checksum, junk before the header, timeout, reset mid-answer, back-to-back requests |
| `test_neuralcore_host.py` | The Python model, the accuracy floor (at least 93%) and the packet code |

The Vivado build and the real board are not covered by these scripts, and have not been run for this design.

## Limits

This is a small demonstration model: four features, four hidden neurons, three classes. It is accurate on the iris data set but it only knows irises, and a flower far outside the measured ranges is still forced into one of the three species.

## Matrix-only host

`software/matrixcore_host.py` is the earlier standalone tool for plain 4×4 matrix multiplication with a CPU reference. It does not talk to the current board design, which now runs the network. Run it on the CPU with `python software/matrixcore_host.py --input software/example.json`.
