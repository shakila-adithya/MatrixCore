# PC tools

These are helper programs that run on the PC. They are **not part of the hardware design**; the hardware itself is the Verilog in [../rtl/](../rtl/), with its testbenches in [../simulation/](../simulation/).

| Folder | What it is |
| --- | --- |
| [software/](software/) | Programs that send commands to the board over UART, and a reference model used to check the hardware |
| [training/](training/) | The PC-side trainer and a Python copy of the on-chip trainer, used to check the hardware results |
| [web/](web/) | The demo web page |
| [scripts/](scripts/) | Test scripts (Icarus Verilog + Python) and the generator for the ROM tables and test vectors |

Run everything from the project root, for example:

```bash
python pc_tools/software/training/train_on_fpga.py --port COM5
bash pc_tools/scripts/test/run_training_verification.sh
```
