# FPGA Implementation

This directory contains the board-level Quartus project and the final RAM-backed real-time ANC implementation. The Quartus project targets an Intel/Altera Cyclone IV `EP4CE6E22C8` device and uses `anc_system_top` as its top-level entity.

## Hardware overview

The default design accepts a shared-data I2S microphone stream, routes the left microphone to primary input `d` and the right microphone to reference input `x`, applies DC blocking, and processes samples with the adaptive ANC core. The enhanced `e1` output is sent to the I2S DAC. The UART output streams aligned input and enhanced samples for capture/debugging.

The ANC core contains two FIR/NLMS paths, a voice activity detector, and RAM-backed coefficient and delay storage. The system top also provides a button-controlled DAC bypass/processed-output selection, status LEDs, and an optional internal digital test signal.

## Build with Quartus

1. Install Intel Quartus Prime Lite 24.1 or a compatible version with Cyclone IV support.
2. Open `ANC.qpf`.
3. Check `ANC.qsf` for the selected FPGA device and board pin assignments. Update these if your board differs.
4. Compile the `ANC` revision.
5. Program the generated `output_files/ANC.sof` using Quartus Programmer.

`ANC.qsf` includes the RTL source list and top-level pin assignments. `Dual_anc.sdc` sets a 20 ns clock constraint for the 50 MHz input clock. Quartus build products such as `db/`, `incremental_db/`, `output_files/`, and `simulation/` are intentionally not tracked; the compiler regenerates them.

## Top-level interface

| Port | Direction | Purpose |
| --- | --- | --- |
| `clk` | input | 50 MHz system clock |
| `rst_n` | input | Active-low reset |
| `btn_sel_n` | input | Active-low button to switch DAC between primary input and enhanced output |
| `mic_sd` | input | Shared serial data from the I2S microphones |
| `i2s_bclk`, `i2s_ws` | output | I2S bit clock and word select, shared with the microphones and DAC |
| `dac_din` | output | Serial audio data to the DAC |
| `uart_txd` | output | UART sample stream (configured for 1 Mbaud in the top level) |
| `led_talking` | output | Active-low voice activity status |
| `led_e1` | output | Active-low processed-output selection status |
| `led_clip` | output | Active-low sticky clipping status |

Check your board schematic before wiring the microphones and DAC. The FPGA pin assignments in `ANC.qsf` are board-specific. A microphone pair with a shared serial output should be configured for complementary left/right slots on the shared I2S bus.

## Useful parameters

Parameters are set in `anc_system_top.v` and `anc_top.v` before synthesis:

- `CLK_DIV` controls the generated I2S sample clock divider (default 48, approximately 16.276 kHz from 50 MHz).
- `DIGITAL_TEST` selects the internal digital noise/speech test source when nonzero; the default is live microphone input.
- `VAD_MULT_MODE` selects the VAD multiplier implementation.
- `K1_MAX` and `K2_MAX` set adaptive filter tap capacities (defaults 128 and 16).
- `K1_LEN`, `K2_LEN`, `MU1_SHIFT`, and `MU2_SHIFT` configure the active filter lengths and adaptation rates.

Several ANC controls are elaboration-time parameters in this hardware version. They are not run-time input ports. In particular, `anc_top` currently ties `cw_rdata` to zero, so the coefficient window does not provide readback in this version.

## Source files

- `anc_system_top.v`: FPGA I/O, reset, test source, DC blockers, ANC integration, and UART streamer.
- `anc_top.v`: sample-level ANC controller and two adaptive paths.
- `fir_mac_ram.v`, `nlms_upd_ram.v`, `z_delay_ram.v`: RAM-backed FIR, NLMS, and sample-history modules.
- `FIR.v`, `NLMS.v`, `z_delay_line.v`: supporting/reference modules retained by the Quartus source list.
- `vad.v`, `vad_mult.v`: voice activity detector and shared multiplier.
- `i2s_*.v`, `dac_mux.v`: audio serial interface.
- `dc_block.v`, `button_toggle.v`, `uart_tx.v`, `rec_streamer.v`: board-level support logic.
- `speech_rom*.hex`, `speech_rom.v`: ROM data and wrapper for the optional digital test source.

## Validation

The checked-in files are the RTL and project inputs. Quartus-generated reports and programming files are not included. Re-run the Quartus compile for your installed tool version and board before using a generated bitstream. The original simulation testbenches remain under `TestBench/` and target the original `RTL/` interfaces; they are not a test suite for this board-level RAM-backed implementation.
