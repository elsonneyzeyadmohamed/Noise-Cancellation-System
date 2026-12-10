# ModelSim / QuestaSim:  do run.do   (run from the folder that holds the .v files)
onfinish stop

if {[file exists work]} {vdel -lib work -all}
vlib work

vlog -timescale 1ns/1ps reset_sync.v i2s_clkgen.v i2s_rx.v i2s_tx.v dac_mux.v i2s_audio_top.v tb_i2s_audio_top.v

vsim -voptargs=+acc work.tb_i2s_audio_top

add wave -divider "Clock / reset"
add wave sim:/tb_i2s_audio_top/clk
add wave sim:/tb_i2s_audio_top/rst_n
add wave sim:/tb_i2s_audio_top/rst

add wave -divider "I2S pins"
add wave sim:/tb_i2s_audio_top/bclk
add wave sim:/tb_i2s_audio_top/ws
add wave sim:/tb_i2s_audio_top/sd
add wave sim:/tb_i2s_audio_top/din

add wave -divider "RX"
add wave sim:/tb_i2s_audio_top/sample_valid
add wave -radix hexadecimal sim:/tb_i2s_audio_top/d
add wave -radix hexadecimal sim:/tb_i2s_audio_top/x

add wave -divider "TX"
add wave sim:/tb_i2s_audio_top/core_valid
add wave -radix hexadecimal sim:/tb_i2s_audio_top/e1
add wave -radix hexadecimal sim:/tb_i2s_audio_top/dut/dac_sample
add wave -radix hexadecimal sim:/tb_i2s_audio_top/dac_l
add wave -radix hexadecimal sim:/tb_i2s_audio_top/dac_r

run -all
wave zoom full
