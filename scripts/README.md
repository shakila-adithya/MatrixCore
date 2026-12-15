# Scripts

| Folder | Runs in | Files | What they do |
| --- | --- | --- | --- |
| [vivado/](vivado/) | Vivado (batch or the Tcl console) | `create_project.tcl`, `build_bitstream.tcl`, `program_board.tcl`, `run_simulations.tcl` | Make the project, build the bitstream, load it onto the board, run the testbenches inside Vivado. Use them in this order for a board build. |
| [test/](test/) | Bash, with Icarus Verilog and Python | `run_training_verification.sh`, `run_iverilog_regression.sh`, `lib_sim.sh` | Run every testbench and Python test. `run_training_verification.sh` is the main one, `run_iverilog_regression.sh` runs everything, and `lib_sim.sh` is a helper the other two use. |
| [generate/](generate/) | Python | `generate_nn_artifacts.py` | Rebuilds the generated Verilog tables, `web/model.js` and the test vectors from `software/inference/nn_model.json` and `training/pc_trainer/iris.csv`. `--check` only reports whether they are out of date. |

Run them from the project root, for example:

```bash
vivado -mode batch -source scripts/vivado/create_project.tcl
bash scripts/test/run_training_verification.sh
python scripts/generate/generate_nn_artifacts.py
```
