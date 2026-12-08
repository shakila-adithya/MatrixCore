# Dual-control implementation baseline

The repository at `D:/Projects/HDL/MatrixCore` had a clean `main` at `86102ebae009bb2e4bc8b5323159b72a2b3f77d2`. The fetch remote was `https://github.com/shakila-adithya/MatrixCore.git`. After fetching, `origin/main` was an ancestor at `a58fd38`. The symmetric difference was 0 remote-only and 22 local-only commits relative to `origin/main`, and 0/0 relative to `origin/nn-demo`. The 22 commits contain the neural-network demo, Iris inference, on-chip training, all-engine build, cycle counters, and subsequent UI changes. The feature branch was created from that verified baseline.

## Commands

Run from the repository root in PowerShell.

```powershell
git rev-parse --show-toplevel
git remote -v
git status --porcelain=v1
git rev-parse HEAD
git fetch --no-tags origin
git rev-list --left-right --count origin/main...main
git rev-list --left-right --count origin/nn-demo...main
git log --oneline origin/main..main
git switch --create feature/board-control-sync 86102eb
python -B scripts/generate_nn_artifacts.py --check
$env:PATH='C:\msys64\ucrt64\bin;C:\msys64\usr\bin;' + $env:PATH
$env:PYTHONDONTWRITEBYTECODE='1'
& 'C:\msys64\usr\bin\bash.exe' scripts/run_iverilog_regression.sh
```

Icarus Verilog 13.0 stable with vvp, Python 3.14.8, and Node v24.12.0 were available. Both the standalone generator consistency check and the full regression exited 0 before new RTL was written. The regression passed five shared tests, six inference tests, two training tests, the matrix-only Python reference, 24 inference Python tests, and 46 Mode B Python tests. The trainer checks included 19 core and 330 UART exact checks. The training server tests emitted two non-failing Python HTTPError cleanup ResourceWarnings.

Local regression logs are under `reports/verification/regression/20261208_160122`, `reports/verification/inference/20261208_160236`, and `reports/verification/training/20261208_160511`.

## Preservation evidence

These are Git object IDs from the verified baseline. Use `git ls-tree HEAD <path>` and a working-tree diff to check that both the recorded and working copies agree.

| Path | Git object ID |
|---|---|
| software/inference/nn_model.json | c58f5d701bec821e9a639dce79fdf69210e822ad |
| rtl/inference/nn_weights_rom.v | ce89287f3eb4bfaebfb542bb15a98fe466d63ba7 |
| rtl/inference/nn_inference_core.v | 02449cb58bfa8a42d6b2cd3dc702119e4946873a |
| rtl/shared/engines | 76c717a1a52136a221b3003ae596dfe4ec1d8636 |
| rtl/training | 52618578d738c3b2bc0b651187b3be3bbfbbae4b |
| software/training | 4c7b1fcf9251a2d2ba6f0d107a5163d06e8a9212 |
| training | aed3963f685be5b84cd345db1cda333925cbd550 |
| web | 0092b0cf3573fe399078b9f495536d82ccdfdb13 |
