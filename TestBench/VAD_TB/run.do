# ============================================================
# Compile, simulate and open VAD waveforms
# Run this file from the directory containing:
#   vad.v, tb_vad.sv, wave.do and the HEX stimulus files
# ============================================================
vlib work

# Compile the DUT and testbench
vlog -sv vad.v tb_vad.sv

# Start simulation with internal signals visible
vsim -voptargs=+acc work.tb_vad

# Load organized waveform groups
do wave.do

# Run until $finish
run -all

# Keep simulator open for waveform inspection
# quit -sim
