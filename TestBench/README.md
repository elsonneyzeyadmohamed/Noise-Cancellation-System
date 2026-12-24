# RTL Testbenches

This directory contains Verilog testbenches and Questa `.do` scripts for the original RTL under `RTL/`:

- `I2S_TX_RX_TB/` exercises the I2S transmitter, receiver, and audio wrapper.
- `VAD_TB/` exercises the voice activity detector.
- `tb_anc_top/` contains the ANC core testbench.

The testbench interfaces target `RTL/`, not the RAM-backed FPGA top in `FPGA/`. Run the `.do` scripts from Questa/ModelSim with the relevant source files compiled into the working library. This repository does not include a single unified simulator setup script.
