# MatrixCore

MatrixCore is an FPGA project that runs a small neural network in hardware on the Digilent Nexys A7-100T. It is built on three interchangeable 4×4 matrix-multiplication engines, because every layer of a neural network is a matrix multiplication followed by an activation.

The task is **classifying iris flowers**. Four measurements go in (sepal length, sepal width, petal length, petal width, in cm). The FPGA runs a trained network and answers with the species: setosa, versicolor or virginica. The network was trained on the classic 150-flower iris data set (see [training/pc_trainer/](training/pc_trainer/)), then converted to 8-bit integers. A Python program talks to the board over USB-UART, and an animated web page shows what is happening.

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

All three give identical results. The `ENGINE` parameter of `inference_top` selects one for a build (default: systolic).

## UART protocol

The board listens at 115,200 baud, 8N1.

| | Bytes | Content |
| --- | --- | --- |
| **Request** | 7 | `A5 6B`, four signed 8-bit inputs, XOR checksum of the four inputs |
| **Response** | 32 | `6B A5`, then 4 hidden values (signed 32-bit little-endian, after bias and shift, before ReLU), 3 scores (signed 32-bit little-endian), 1 species byte (0 setosa, 1 versicolor, 2 virginica), XOR checksum of those 29 payload bytes |

The inputs are the measurements converted to int8: `round((value - mean) / std * 32)`, clamped to -128..127 (the mean and std are in `software/inference/nn_model.json`). Bad requests get no answer. A wrong checksum, a framing error or a pause longer than 0.1 s inside a request lights the error LED and the board waits for a new header.

LEDs: `LED[0]` busy, `LED[1]` last request succeeded, `LED[2]` last request failed.

## Repository guide

The project has two modes, each with its own top module, RTL folder, host script and tests. Shared blocks live in `rtl/shared/`.

| Location | Mode A: run the trained network | Mode B: train on the FPGA |
| --- | --- | --- |
| Top module | `rtl/inference/inference_top.v` | `rtl/training/training_top.v` |
| RTL | [rtl/inference/](rtl/inference/): `nn_inference_core`, `nn_packet_controller`, `bias_shift`, `relu_clamp`, generated `nn_weights_rom` | [rtl/training/](rtl/training/) |
| Host script | [software/inference/](software/inference/): `run_inference.py`, `nn_server.py`, `nn_model.json` | [software/training/](software/training/) |
| Tests | [simulation/inference/](simulation/inference/) | [simulation/training/](simulation/training/) |
| PC side | [training/pc_trainer/](training/pc_trainer/): the float trainer and `iris.csv` | [training/fpga_trainer_model/](training/fpga_trainer_model/) |

| Shared location | What you'll find |
| --- | --- |
| [rtl/shared/](rtl/shared/) | `engines/` (`matrix_engine`, with `sequential/`, `parallel/` and `systolic/`), `arith/` (`mac_unit`), `uart/` (`uart_rx`, `uart_tx`) |
| [simulation/shared/](simulation/shared/) | Testbenches for the MAC, the engines and the UART blocks |
| [web/](web/) | The animated demo page (Mode A) |
| [software/matrix_only/](software/matrix_only/) | The earlier plain-matrix host tool |
| [scripts/](scripts/) and [constraints/](constraints/) | Build and test scripts, plus board pin and clock constraints |

## Training and the model file

`training/pc_trainer/train.py` trains the network (Python standard library only), converts it to integers and writes `software/inference/nn_model.json`, which is the single source of truth: weights, biases, shift, input scaling, class names and the measured accuracy.

```bash
python training/pc_trainer/train.py                           # retrain, prints accuracy and writes the model
python scripts/generate_nn_artifacts.py            # regenerate the Verilog ROMs, web/model.js and the test vectors
```

The generator writes `rtl/inference/nn_weights_rom.v`, `web/model.js` and `simulation/inference/nn_vectors_pkg.sv`. The test run fails (`--check`) if any of them is out of date, so the Python model, the hardware and the web page cannot drift apart.

## Mode A: run the trained network

The new-sample flower used below is 6.1, 2.8, 4.6, 1.4 cm. It is not a row of the iris data set, so the network has never seen it. The expected answer is **versicolor** (scores -1302, 2096, -844).

**1. Without the board (simulation).** The flower goes through the board's UART pins at the real 100 MHz clock and 115200 baud, and the answer is checked against the Python model:

```bash
bash scripts/demo_sim.sh
python software/inference/run_inference.py --new-sample      # the CPU model alone
python software/inference/nn_server.py                       # demo page at http://localhost:8000
```

**2. On the Nexys A7-100T.** Needs Vivado with Artix-7 support. The board is wired to the PC over its USB cable (JTAG and serial share it).

```bash
# create the project and build the bitstream (about 5-15 minutes)
vivado -mode batch -source scripts/create_project.tcl -tclargs inference all
vivado -mode batch -source scripts/build_bitstream.tcl -tclargs inference_all
# program the board, then press the CPU RESET button once
vivado -mode batch -source scripts/program_board.tcl -tclargs build/inference_all/inference_top.bit
# find the serial port, install pyserial, send the new flower
python -m pip install -r software/requirements.txt
python software/inference/run_inference.py --list-ports
python software/inference/run_inference.py --new-sample --port COM5
```

The last command prints the measurements, the integer inputs, the CPU model's answer and the FPGA's answer. A good run ends with `PASS: FPGA result matches CPU model`. `all` builds the three matrix engines into one bitstream, so you never rebuild to compare them. To build just one engine use `sequential`, `parallel` or `systolic` instead (folders follow, e.g. `inference_parallel`). `build_bitstream.tcl` prints the worst negative slack; it must be 0 or positive.

LEDs: `LED[0]` busy, `LED[1]` last request succeeded, `LED[2]` last request failed. If the host times out: check the COM port, that the bitstream is programmed, and that you pressed CPU RESET.

**All three engines on the board, with real clock cycles.** The default bitstream (`inference all`) holds the sequential, parallel and systolic engines. A second request type, `A5 6C | engine | x0..x3 | xor`, picks one and the board answers with the usual result plus a hardware counter: clock cycles of the whole run and of each layer. The old request (`A5 6B ...`) still works and runs the systolic engine.

```bash
python software/inference/run_inference.py --new-sample --port COM5 --engine all
```

prints one line per engine. The numbers to expect, which the testbench checks in simulation: one 4x4 product takes 96 / 6 / 12 clocks (sequential / parallel / systolic); with 2 clocks of start and done per layer a layer counts 98 / 8 / 14, and the whole run 198 / 18 / 30 clocks (1.98 / 0.18 / 0.30 microseconds at 100 MHz). If the board shows different numbers, that is a real finding. The UART round trip (about 3 ms at 115200 baud) is far longer than the compute, so it is not what is being compared.

The demo page's **Engine** switch (Sequential, Parallel, Systolic) changes how the multiplication is animated. With the server started as `nn_server.py --port COM5` it also asks the board to run that engine, and the label next to the switch shows the cycles the board counted. Without a board it shows the simulated per-product numbers (96, 6, 12). A bitstream built with a single engine does not understand the engine request, so use `all` for this. A badge next to the title shows whether the board's numbers match the browser's own calculation.

## Mode B: the FPGA trains the network itself

Here nothing is pre-trained. The chip starts from **random weights** and learns the iris task from the 120 training flowers built into the design, then scores itself on the 30 test flowers it never trained on. Top module: `rtl/training/training_top.v`.

**What happens on the chip** (`trainer_core.v`, one flower at a time, about 100 clock cycles each):
1. forward pass: the network's guess; 2. error against a one-hot target; 3. backward pass: how much each weight contributed; 4. update every weight a little (learning rate 2^-7). After 100 passes over the flowers it runs all 150 flowers without learning and counts the right answers.

Weights are 16-bit with 8 fraction bits, so tiny updates are not lost. Random starting weights come from a 16-bit LFSR whose seed you choose. This block has its own multiplier; it does not use the three matrix engines, which are 8-bit only.

`training/fpga_trainer_model/fixed_point_trainer.py` is the same algorithm in Python integers, and the testbenches check the chip against it **bit for bit**. Settings (learning rate, epochs) were picked by training accuracy over 16 random seeds, not by the test flowers.

**Measured (Python model, same arithmetic as the chip):** test accuracy over 8 random starts: **96.7% to 100%, mean 97.9%** (29 or 30 of 30 right). Seed `0xACE1` (the default): 117/120 training and 29/30 test. With only 30 test flowers one flower is 3.3 points.

**Without the board (simulation)**, the whole story through the UART pins: train, poll progress, read the weights back, classify flowers including the made-up one:

```bash
bash scripts/run_training_verification.sh
python software/training/train_on_fpga.py                  # the Python model of the chip, in the terminal
python software/training/training_server.py                # the same, with the web page (below)
```

**On the Nexys A7-100T** (same pins and constraints as Mode A):

```bash
vivado -mode batch -source scripts/create_project.tcl -tclargs training
vivado -mode batch -source scripts/build_bitstream.tcl -tclargs training
vivado -mode batch -source scripts/program_board.tcl -tclargs build/training/training_top.bit
# press CPU RESET, then:
python software/training/train_on_fpga.py --port COM5
```

The script starts training, prints the epoch counter, shows how many flowers the chip got right (training and test), reads the learned weights back, classifies the made-up flower 6.1, 2.8, 4.6, 1.4 cm, and ends with `PASS: the chip trained itself and matches the Python model exactly`. It takes about a second. Use `--seed` to start from different random weights (the result then differs, and is compared with the model for that seed).

**The web page for Mode B** is the same page, opened in training mode by its own server. Start the training server, open http://localhost:8000, and use the buttons:

```bash
python software/training/training_server.py                # Python model of the chip
python software/training/training_server.py --port COM5    # the real board (training bitstream)
```

- **Train on the FPGA** starts training. Set the random seed (or press **Random**) and the number of epochs first. A progress bar counts the epochs, and the chip's own count of right answers appears when it finishes: training flowers out of 120, and test flowers out of 30 that it never trained on.

  The chip finishes in milliseconds, too fast to watch, so after it is done the page **replays** the training slowly (3 to 8 seconds, **Skip animation** to jump ahead): the lines of the network grow, a chart draws accuracy and error epoch by epoch, then the 30 test flowers light up one by one (filled = right, orange ring = wrong). The replay is computed by the Python model of the chip, which is proven bit-exact against the Verilog; with a board connected, the server checks that the chip's final weights equal the replay's, and the badge says so.
- The network diagram starts with dashed lines (no weights yet), shows the random start, then **morphs into the weights the chip learned**. Green lines boost the next neuron, orange ones reduce it, thicker means stronger.
- The sliders and the **Typical ...** and **New flower** buttons then classify a flower with the trained weights. The hidden values, the three sums and the winning species appear on the diagram.
- **The systolic animation.** A few seconds after the test results appear (or as soon as you move a slider), the page switches to the same systolic animation as Mode A, running **the weights the chip just learned**, with its own flower sliders. The weights are converted from 16-bit to 8-bit by the PC (`training/fpga_trainer_model/quantise_for_inference.py`) because the animation works in 8-bit; the chips at the top show the accuracy before and after the conversion (for the default seed 29/30 both ways, and the two versions agree on 149 of 150 flowers). For every flower the page also asks the chip (`POST /forward`), and the badge shows **the chip's own answer** and whether the animation agrees. On the rare near-tie where 8-bit and 16-bit differ, the badge turns orange and says so. The animation itself is computed by the browser; only the answer comes from the chip. "Training results" at the top returns to the training view.
- With the board, the weights are read back from the chip once it has stopped, and the badge says whether they are identical to the Python model. The weights cannot be read while the chip is learning, so during training you see the epoch count, not changing weights.
- There is no mode switch on the page: each server opens the mode its bitstream belongs to (`nn_server.py` for Mode A, `training_server.py` for Mode B).

UART protocol (9-byte request `A5 7C | cmd | 4 bytes | xor`, answer `7C A5 | cmd | payload | xor`): `01` TRAIN (seed, epochs), `02` STATUS (working, epoch, train hits, test hits), `03` CLASSIFY (4 int8 measurements, answer: 3 sums and the species), `04` DUMP (the 84 bytes of learned weights), `FF` refusal (busy or not trained yet). Details are in the header of `rtl/training/trainer_controller.v`.

## Using the board's buttons (both modes)

The board is a front panel as well, in Mode A and Mode B alike (`rtl/shared/panel/board_panel.v`). The PC page keeps working at the same time: the chip takes requests from the PC and from the buttons in turn, and the page **follows the board** (it polls `GET /panel` every 0.4 s: the sliders move when you press the buttons, and when you press Play on the board the page runs the same flower; in Mode B after training it jumps to the classify page).

| Control | What it does |
|---|---|
| BTNL / BTNR | previous / next measurement (sepal length, sepal width, petal length, petal width) |
| BTNU / BTND | +0.1 / -0.1 cm on the selected measurement (hold to repeat, faster after a second); stops at the end of the page's slider range |
| BTNC | **Play**: classify the flower. Mode B with SW15 up: **train** instead |
| SW1:0 | matrix engine: 0 sequential, 1 parallel, 2 or 3 systolic |
| SW7:4 | Mode B: number of epochs = value x 25 (0 means 100) |
| SW13 | Mode B: classify on the 8-bit matrix engines (works once the PC has loaded the weights, otherwise on the chip's own 16-bit network) |
| SW14 | show the species as a number instead of its name: 0 setosa, 1 versicolor, 2 virginica |
| SW15 | Mode B: BTNC trains (up) or classifies (down) |
| CPU RESET | resets the chip (the learned weights are lost) |

The 7-segment display shows the measurement being edited on the left (`SL 5.9` = sepal length 5.9 cm; L is length, u is width) and the answer on the right: `SEtO`, `VErS` or `VIrG`, `----` before the first answer, the epoch while training, and the species number (SW14), and for 2 s after you start a training the random seed in hex (the seed is a free-running counter sampled when you press, so repeat a run from the PC page with that seed). LED[2:0] show the species, LED[3] busy, LED[4] error, LED[5] last request ok, LED[7:6] the engine that ran, LED[15:8] the training progress in Mode B (LED[11:8] the selected measurement in Mode A).

Without a PC, Mode B can train and classify on the chip's own network. The 8-bit matrix-engine path (SW13) needs the PC to write the converted weights after training, because that conversion runs in software. The PANEL request that the page uses is `A5 6D ...` in Mode A and command `05` in Mode B. The pin assignments are in `constraints/nexys_a7_100t.xdc`; the starting flower and the conversion of 0.1 cm steps to the network's int8 inputs are generated from `nn_model.json` (`rtl/shared/panel/panel_features_rom.v`).

## Test

From Bash with Icarus Verilog and Python 3 installed:

```bash
bash scripts/run_iverilog_regression.sh    # everything
bash scripts/run_inference_verification.sh # only Mode A (pretrained network)
bash scripts/run_training_verification.sh  # only Mode B (training on the chip)
```

| Suite | What it checks |
| --- | --- |
| `tb_mac_pe`, `tb_matrix_engines`, `tb_matrix_advanced` | The MAC, processing element and all three engines |
| `tb_uart_rx_advanced`, `tb_uart_tx_advanced` | The UART blocks |
| `tb_relu_clamp` | ReLU and clamp, including the int32 extremes |
| `tb_bias_shift` | Bias and arithmetic shift against exact integer division, including negatives and extremes |
| `tb_new_sample_demo` | A new flower through the real pins at 100 MHz and 115200 baud, answer checked against the Python model |
| `tb_nn_inference_core` | The whole network against the Python integer model, for all three engines: all 150 flowers, extreme values and 300 random inputs, and inputs where two scores tie, hidden values, scores and species compared exactly |
| `tb_inference_uart` | The board top through its UART pins: valid requests, bad checksum, junk before the header, timeout, reset mid-answer, back-to-back requests |
| `tb_trainer_core` | The on-chip trainer against the Python integer model, bit for bit: weights after epochs 1, 2, 5 and 100, final weights and right-answer counts for two random starts, and classification including tied scores |
| `tb_training_uart` | Mode B through its UART pins: train, progress polling, weights read back, classification, refusals while busy or untrained, bad requests, timeout |
| `test_fixed_point_trainer.py`, `test_quantise_for_inference.py`, `test_train_on_fpga.py`, `test_training_server.py` | The integer trainer (random numbers, rounding, learning from scratch), the 16-bit to 8-bit conversion of learned weights, the Mode B packet code, and the Mode B web server (simulated chip, board errors, live HTTP requests) |
| `test_run_inference.py` | The Python model, the accuracy floor (at least 93%) and the packet code |

The Vivado build and the real board are not covered by these scripts, and have not been run for this design (neither mode).

## Limits

This is a small demonstration model: four features, four hidden neurons, three classes. The on-chip trainer is a small fixed-point implementation and is only checked on the iris data. It is accurate on the iris data set but it only knows irises, and a flower far outside the measured ranges is still forced into one of the three species.

## Matrix-only host

`software/matrix_only/matrixcore_host.py` is the earlier standalone tool for plain 4×4 matrix multiplication with a CPU reference. It does not talk to the current board design, which now runs the network. Run it on the CPU with `python software/matrix_only/matrixcore_host.py --input software/matrix_only/example.json`.
