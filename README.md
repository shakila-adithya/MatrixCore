# MatrixCore

MatrixCore is an FPGA project that runs a small neural network in hardware on the Digilent Nexys A7-100T. It is built on three interchangeable 4×4 matrix-multiplication engines, because every layer of a neural network is a matrix multiplication followed by an activation.

The task is **classifying iris flowers**. Four measurements go in (sepal length, sepal width, petal length, petal width, in cm). The FPGA **trains the network itself** on the classic 150-flower iris data set, then answers with the species: setosa, versicolor or virginica. A Python program talks to the board over USB-UART, the board's buttons and display work on their own, and an animated web page shows what is happening. A separate PC-side trainer ([pc_tools/training/pc_trainer/](pc_tools/training/pc_trainer/)) made the model file that fixes the input scaling and the test vectors.

Measured accuracy of the PC-trained integer network (the model file, which the testbenches use as a reference): **96.7%** (29 of 30) on flowers held out of training, **95.3%** in 5-fold cross-validation. With only 30 test flowers, one flower is 3.3 points, so treat these as roughly 95%. The on-chip trainer's own accuracy is below.

## How the trained network runs on the board

After the chip has trained (16-bit weights), the PC converts the weights to 8 bits and loads them into the matrix-engine network, which then classifies flowers.

```mermaid
flowchart LR
    PC["PC: Python or browser"] -->|"requests over USB-UART"| RX["uart_rx"]
    RX --> CTL["trainer_controller"]
    CTL --> TRN["trainer_core<br/>(trains itself)"]
    CTL -->|"8-bit weights, flower"| CORE["nn_inference_core"]
    CTL --> TX["uart_tx"]
    TX -->|"answers"| PC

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

All three give identical results. `training_top` builds all three into one bitstream (`ENGINE=3`); the PC (request `20`/`21`/`22`) or the board's SW0 picks which one runs, and the hardware counts the clock cycles of each run: one 4x4 product takes 96 / 6 / 12 clocks (sequential / parallel / systolic), a layer counts 98 / 8 / 14 with 2 clocks of start and done, and a whole run 198 / 18 / 30 clocks.

## Repository guide

| Location | What you'll find |
| --- | --- |
| [rtl/training/](rtl/training/) | The top module `training_top.v`, `trainer_core`, `trainer_controller` (the UART protocol), `lfsr16`, the generated `train_data_rom` |
| [rtl/shared/](rtl/shared/) | `engines/` (`matrix_engine`, with `sequential/`, `parallel/` and `systolic/`), `arith/` (`mac_unit`), `network/` (`nn_inference_core`, `bias_shift`, `relu_clamp`), `panel/` (the board's buttons and display), `uart/` (`uart_rx`, `uart_tx`) |
| [simulation/training/](simulation/training/) | Testbenches for the trainer and the board top through its UART pins |
| [simulation/shared/](simulation/shared/) | Testbenches for the MAC, the engines, the UART blocks, the network core and the panel, and the generated test vectors |
| [pc_tools/software/training/](pc_tools/software/training/) | `train_on_fpga.py` (host script) and `training_server.py` (web page server) |
| [pc_tools/software/inference/](pc_tools/software/inference/) | `nn_model.json` (the model file) and `run_inference.py`, the Python integer reference model the other code builds on |
| [pc_tools/training/](pc_tools/training/) | `pc_trainer/` (the float trainer and `iris.csv`) and `fpga_trainer_model/` (the integer model of the on-chip trainer, and the 16-bit to 8-bit conversion) |
| [pc_tools/web/](pc_tools/web/) | The animated demo page |
| [pc_tools/software/matrix_only/](pc_tools/software/matrix_only/) | The earlier plain-matrix host tool |
| [constraints/](constraints/) | Board pin and clock constraints |

## Training and the model file

`pc_tools/training/pc_trainer/train.py` trains the network (Python standard library only), converts it to integers and writes `pc_tools/software/inference/nn_model.json`, which is the single source of truth: weights, biases, shift, input scaling, class names and the measured accuracy.

```bash
python pc_tools/training/pc_trainer/train.py                           # retrain, prints accuracy and writes the model
python pc_tools/scripts/generate/generate_nn_artifacts.py            # regenerate the Verilog ROMs, pc_tools/web/model.js and the test vectors
```

The generator writes `pc_tools/web/model.js`, `simulation/shared/nn_vectors_pkg.sv` (test vectors and the model's 15 weight words), `rtl/shared/panel/panel_features_rom.v`, `rtl/training/train_data_rom.v` and `simulation/training/trainer_vectors_pkg.sv`. The test run fails (`--check`) if any of them is out of date, so the Python model, the hardware and the web page cannot drift apart.

## Training on the chip

Here nothing is pre-trained. The chip starts from **random weights** and learns the iris task from the 120 training flowers built into the design, then scores itself on the 30 test flowers it never trained on. Top module: `rtl/training/training_top.v`.

**What happens on the chip** (`trainer_core.v`, one flower at a time, about 100 clock cycles each):
1. forward pass: the network's guess; 2. error against a one-hot target; 3. backward pass: how much each weight contributed; 4. update every weight a little (learning rate 2^-7). After 100 passes over the flowers it runs all 150 flowers without learning and counts the right answers.

Weights are 16-bit with 8 fraction bits, so tiny updates are not lost. Random starting weights come from a 16-bit LFSR whose seed you choose. This block has its own multiplier; it does not use the three matrix engines, which are 8-bit only.

`pc_tools/training/fpga_trainer_model/fixed_point_trainer.py` is the same algorithm in Python integers, and the testbenches check the chip against it **bit for bit**. Settings (learning rate, epochs) were picked by training accuracy over 16 random seeds, not by the test flowers.

**Measured (Python model, same arithmetic as the chip):** test accuracy over 8 random starts: **96.7% to 100%, mean 97.9%** (29 or 30 of 30 right). Seed `0xACE1` (the default): 117/120 training and 29/30 test. With only 30 test flowers one flower is 3.3 points.

**Without the board (simulation)**, the whole story through the UART pins: train, poll progress, read the weights back, classify flowers including the made-up one:

```bash
bash pc_tools/scripts/test/run_training_verification.sh
python pc_tools/software/training/train_on_fpga.py                  # the Python model of the chip, in the terminal
python pc_tools/software/training/training_server.py                # the same, with the web page (below)
```

**On the Nexys A7-100T.** Needs Vivado with Artix-7 support. The board is wired to the PC over its USB cable (JTAG and serial share it).

```bash
# in Vivado: new project for xc7a100tcsg324-1, add rtl/shared, rtl/training and the .xdc file,
# top = training_top, generate the bitstream and program the board. Press CPU RESET, then:
python pc_tools/software/training/train_on_fpga.py --port COM5
```

The script starts training, prints the epoch counter, shows how many flowers the chip got right (training and test), reads the learned weights back, classifies the made-up flower 6.1, 2.8, 4.6, 1.4 cm, and ends with `PASS: the chip trained itself and matches the Python model exactly`. It takes about a second. Use `--seed` to start from different random weights (the result then differs, and is compared with the model for that seed).

**The web page** is served by the training server. Start the training server, open http://localhost:8000, and use the buttons:

```bash
python pc_tools/software/training/training_server.py                # Python model of the chip
python pc_tools/software/training/training_server.py --port COM5    # the real board (training bitstream)
```

- **Train on the FPGA** starts training. Set the random seed (or press **Random**) and the number of epochs first. A progress bar counts the epochs, and the chip's own count of right answers appears when it finishes: training flowers out of 120, and test flowers out of 30 that it never trained on.

  The chip finishes in milliseconds, too fast to watch, so after it is done the page **replays** the training slowly (3 to 8 seconds, **Skip animation** to jump ahead): the lines of the network grow, a chart draws accuracy and error epoch by epoch, then the 30 test flowers light up one by one (filled = right, orange ring = wrong). The replay is computed by the Python model of the chip, which is proven bit-exact against the Verilog; with a board connected, the server checks that the chip's final weights equal the replay's, and the badge says so.
- The network diagram starts with dashed lines (no weights yet), shows the random start, then **morphs into the weights the chip learned**. Green lines boost the next neuron, orange ones reduce it, thicker means stronger.
- The sliders and the **Typical ...** and **New flower** buttons then classify a flower with the trained weights. The hidden values, the three sums and the winning species appear on the diagram.
- **The systolic animation.** A few seconds after the test results appear (or as soon as you move a slider), the page switches to the systolic animation, running **the weights the chip just learned**, with its own flower sliders. The weights are converted from 16-bit to 8-bit by the PC (`pc_tools/training/fpga_trainer_model/quantise_for_inference.py`) because the animation works in 8-bit; the chips at the top show the accuracy before and after the conversion (for the default seed 29/30 both ways, and the two versions agree on 149 of 150 flowers). For every flower the page also asks the chip (`POST /forward`), and the badge shows **the chip's own answer** and whether the animation agrees. On the rare near-tie where 8-bit and 16-bit differ, the badge turns orange and says so. The animation itself is computed by the browser; only the answer comes from the chip. "Training results" at the top returns to the training view.
- With the board, the weights are read back from the chip once it has stopped, and the badge says whether they are identical to the Python model. The weights cannot be read while the chip is learning, so during training you see the epoch count, not changing weights.

UART protocol (9-byte request `A5 7C | cmd | 4 bytes | xor`, answer `7C A5 | cmd | payload | xor`): `01` TRAIN (seed, epochs), `02` STATUS (working, epoch, train hits, test hits), `03` CLASSIFY (4 int8 measurements, answer: 3 sums and the species), `04` DUMP (the 84 bytes of learned weights), `FF` refusal (busy or not trained yet). Details are in the header of `rtl/training/trainer_controller.v`.

## Using the board's buttons

The board is a front panel as well (`rtl/shared/panel/board_panel.v`). The PC page keeps working at the same time: the chip takes requests from the PC and from the buttons in turn. Each source only sees its own answers: a run the page asks for never changes the board's display or its answer count, and the page asks the chip only when a run starts (Play), not when a slider, the engine or the board's buttons move. The page **follows the board** on every page (it polls `GET /panel` four times a second): the sliders move when you press the buttons, the engine selector follows the switch, Play on the board runs the same flower on the page, and a training started on the board shows up on the Training page (progress, chart, results) and unlocks Classify.

| Control | What it does |
|---|---|
| BTNL / BTNR | previous / next measurement (sepal length, sepal width, petal length, petal width) |
| BTNU / BTND | +0.1 / -0.1 cm on the selected measurement (hold to repeat); stops at the end of the page's slider range |
| BTNC | **Play**: classify the flower. With SW15 up: **train** (random seed, 100 epochs) |
| SW0 | engine: every flip goes to the next engine (sequential, parallel, systolic, then round again) |
| SW15 | BTNC trains (up) or classifies (down) |
| CPU RESET | resets the chip (the learned weights are lost) |

The 7-segment display shows the measurement being edited on the left (`PL 4.6` = petal length 4.6 cm; L is length, u is width) and the species number on the right: **0** setosa, **1** versicolor, **2** virginica (`-` before the first answer). Both update as you press the buttons, and the page shows the same values. For 1.5 s after an SW0 flip the right side names the engine instead: `SEq`, `PAr` or `SYS`. The LEDs are not used. Play does nothing until the chip has been trained.

Without a PC, the chip can train and classify on its own network. The 8-bit matrix-engine path is used once the PC has loaded the weights, and it needs the PC to write the converted weights after training, because that conversion runs in software. The PANEL request that the page uses is command `05`. The pin assignments are in `constraints/nexys_a7_100t.xdc`; the starting flower and the conversion of 0.1 cm steps to the network's int8 inputs are generated from `nn_model.json` (`rtl/shared/panel/panel_features_rom.v`).

## Test

From Bash with Icarus Verilog and Python 3 installed:

```bash
bash pc_tools/scripts/test/run_iverilog_regression.sh    # everything
bash pc_tools/scripts/test/run_training_verification.sh  # the network, the panel and the trainer (the design itself)
```

| Suite | What it checks |
| --- | --- |
| `tb_mac_pe`, `tb_matrix_engines`, `tb_matrix_advanced` | The MAC, processing element and all three engines |
| `tb_uart_rx_advanced`, `tb_uart_tx_advanced` | The UART blocks |
| `tb_relu_clamp` | ReLU and clamp, including the int32 extremes |
| `tb_bias_shift` | Bias and arithmetic shift against exact integer division, including negatives and extremes |
| `tb_nn_inference_core` | The whole network against the Python integer model, for all three engines: all 150 flowers, extreme values and 300 random inputs, and inputs where two scores tie, hidden values, scores and species compared exactly |
| `tb_board_panel` | The board panel: button and switch handling, display, the int8 conversion ROM, the requests the buttons make |
| `tb_trainer_core` | The on-chip trainer against the Python integer model, bit for bit: weights after epochs 1, 2, 5 and 100, final weights and right-answer counts for two random starts, and classification including tied scores |
| `tb_training_uart` | The board top through its UART pins: train, progress polling, weights read back, classification, refusals while busy or untrained, bad requests, timeout |
| `test_fixed_point_trainer.py`, `test_quantise_for_inference.py`, `test_train_on_fpga.py`, `test_training_server.py` | The integer trainer (random numbers, rounding, learning from scratch), the 16-bit to 8-bit conversion of learned weights, the packet code, and the web server (simulated chip, board errors, live HTTP requests) |
| `test_run_inference.py` | The Python reference model and the accuracy floor (at least 93%) |

The Vivado build and the real board are not covered by these scripts, and have not been run for this design.

## Limits

This is a small demonstration model: four features, four hidden neurons, three classes. The on-chip trainer is a small fixed-point implementation and is only checked on the iris data. It is accurate on the iris data set but it only knows irises, and a flower far outside the measured ranges is still forced into one of the three species.

## Matrix-only host

`pc_tools/software/matrix_only/matrixcore_host.py` is the earlier standalone tool for plain 4×4 matrix multiplication with a CPU reference. It does not talk to the current board design, which now runs the network. Run it on the CPU with `python pc_tools/software/matrix_only/matrixcore_host.py --input pc_tools/software/matrix_only/example.json`.
