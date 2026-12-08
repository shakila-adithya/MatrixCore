# MatrixCore

MatrixCore is an FPGA project for exploring how hardware architecture changes the way a matrix multiplication runs. It implements the same operation, `C = A × B`, in three ways on the Digilent Nexys A7-100T. A Python program sends matrices to the FPGA and checks the result against a CPU reference.

How do you trade arithmetic hardware, clock cycles, and data movement when every design must produce the same answer? Matrix multiplication makes those choices easy to see. Each output cell is a dot product, and a designer can compute those dot products one at a time or distribute the work across an array.

## Three ways to compute the same product

| Engine | How it works | Design choice |
| --- | --- | --- |
| **Sequential** | Reuses one multiply-accumulate unit across all output cells. | Shares arithmetic hardware and spends more cycles on each matrix. |
| **Broadcast parallel** | Gives each output cell a multiply-accumulate unit and broadcasts the required row and column values each cycle. | Computes all output cells at once, with shared input signals feeding multiple units. |
| **Systolic** | Passes input values between neighboring processing elements in a timed sequence. Each element keeps the running sum for one output cell. | Uses local connections and reuses input values as they travel through the array. |

Each FPGA build selects one engine. All three share the same host interface, so the input matrices and expected results stay the same when switching between builds. The Verilog engines take a parameter for the square matrix size. The board interface uses fixed 4×4 matrices with signed 8-bit inputs and signed 32-bit results.

## From Python to the FPGA and back

```mermaid
flowchart LR
    A["Python host"] -->|"Matrices A and B over USB-UART"| B["FPGA UART controller"]
    B --> C["Selected matrix engine"]
    C -->|"Matrix C"| B
    B -->|"Matrix C over USB-UART"| A
```

The host sends one request at a time over the board's USB-UART connection at 115,200 baud. The controller checks the request checksum, starts the selected engine, and sends the resulting matrix back. The host validates the response and compares all 16 values with the CPU calculation. The UART round-trip includes serial transfer and host overhead. Core latency is measured separately in clock cycles.

## Try the matrix operation

From the repository root, run the bundled example with Python 3:

```bash
python software/matrixcore_host.py --input software/example.json
```

This uses the CPU reference and needs only Python's standard library. To try different inputs, pass a JSON file with keys `A` and `B`. Each matrix must contain four rows of four integers from −128 to 127. Add `--relu` to clamp negative outputs to zero on the host, as in a simple integer neural-network layer.

## Neural network demo

[web/](web/) holds an animated page, "Should I take an umbrella?", showing a tiny network (4 weather readings, 4 hidden neurons with ReLU, 2 choices). Each layer is one 4×4 matrix multiplication, the job MatrixCore does. Open `web/index.html` directly to compute in the browser. To compute each layer with the Python host instead, run:

```bash
python software/nn_server.py              # CPU reference
python software/nn_server.py --port COM5  # on the FPGA, checked against the CPU
```

Then open http://localhost:8000. A badge by the title shows where the numbers were computed and whether they match the browser's own calculation.

## Build and explore

- **Simulate the design.** From Bash with Icarus Verilog and Python 3 available, run `bash scripts/run_iverilog_regression.sh`. For the expanded UART regression, run `bash scripts/run_uart_verification.sh regression`.
- **Create a Vivado project.** With Artix-7 device support installed, open the Vivado Tcl Console at the repository root and run `source scripts/create_project.tcl`. The default project uses the systolic engine. To select an engine from a shell with Vivado on the path, run `vivado -mode batch -source scripts/create_project.tcl -tclargs sequential`, using `sequential`, `parallel`, or `systolic`. Each project is created under `build/<engine>/`.
- **Connect the host.** Once the board has been programmed, reset it, install the serial dependency with `python -m pip install -r software/requirements.txt`, and add `--port COM5` to the example command. Replace `COM5` with the board's serial port.

## Repository guide

| Location | What you'll find |
| --- | --- |
| [rtl/](rtl/) | Matrix engines, arithmetic modules, and the FPGA UART controller |
| [software/](software/) | Python host and sample matrices |
| [simulation/](simulation/) | SystemVerilog testbenches |
| [scripts/](scripts/) and [constraints/](constraints/) | Build and simulation scripts, plus board pin and clock constraints |
