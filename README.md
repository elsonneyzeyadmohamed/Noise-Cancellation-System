# FPGA Adaptive Noise Cancellation System

Real-time, two-microphone adaptive noise cancellation implemented in Verilog for an Intel/Altera Cyclone IV FPGA. The hardware design captures stereo I2S microphone data, filters it, runs an adaptive ANC core, and sends the enhanced signal to an I2S DAC. A UART stream can also report captured and enhanced samples.

![Complete FPGA noise cancellation hardware setup](docs/images/hardware-assembled-system.png)

## Project contents

- [`FPGA/`](FPGA/README.md) contains the board-level Quartus project and the RAM-backed FPGA implementation. This is the hardware deliverable.
- [`RTL/`](RTL/README.md) contains the original parameterized ANC core and its simulation-oriented blocks before steering area optimization to map hardware of FPGA.
- [`TestBench/`](TestBench/README.md) contains testbenches for the original RTL.
- [`MATLAB/`](MATLAB/) contains the fixed-point model, coefficient/profile scripts, audio inputs, and example results.
- [`golden_vectors_sc8/`](golden_vectors_sc8/README.md) contains reference vectors for fixed-point checking.
- [`docs/Noise-Cancellation-Presentation.pdf`](docs/Noise-Cancellation-Presentation.pdf) introduces the motivation and example use cases.
- [`results/`](results/README.md) contains recorded audio and hardware/analysis images.

## FPGA quick start

1. Open `FPGA/ANC.qpf` in Intel Quartus Prime Lite 24.1 or a compatible version.
2. Confirm the target device and pin assignments in `FPGA/ANC.qsf` match your board.
3. Compile the `ANC` project revision. The top-level entity is `anc_system_top`.
4. Program the generated `.sof` onto the FPGA.

The default top-level configuration uses live I2S microphone input. Hardware connections, parameters, and the standalone compile flow are documented in [`FPGA/README.md`](FPGA/README.md).

## Signal path

```text
I2S microphones -> DC blockers -> adaptive ANC + VAD -> I2S DAC
                                              \-> UART sample stream
```

The adaptive core uses two FIR/NLMS stages and a voice activity detector. Tap storage and sample histories in the FPGA version use RAM-backed modules to reduce register use. The MATLAB and original RTL directories provide modeling and reference material; their interfaces and default parameters are not identical to the FPGA top-level design.

## Notes

- The Quartus project targets device `EP4CE6E22C8`; verify the target and board pinout before compiling for different hardware.
- The repository does not include Quartus-generated build databases or programming output. Quartus creates those locally.
- The included speech ROM files support the optional internal digital test mode. They are source inputs, not build output.
- The project includes a `LICENSE` file; see it for reuse terms.
