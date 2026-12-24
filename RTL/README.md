# Reference RTL

This directory contains the original parameterized, sample-level ANC implementation: two FIR/NLMS adaptive paths, the VAD, and the I2S interface blocks. It is retained as a reference and for the testbenches under `TestBench/`.

The board-level RAM-backed implementation used by the Quartus project is in [`../FPGA/`](../FPGA/README.md). Its top-level ports and parameter defaults differ from the modules here. Open the repository [README](../README.md) for the project overview.
