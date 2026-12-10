quit -sim
if {[file exists work]} { vdel -lib work -all }
vlib work
vmap work work
vlog -sv +acc i2s_clkgen.v i2s_tx.v i2s_models.v tb_i2s_tx_typical.v
vsim -t 1ps -voptargs=+acc work.tb_i2s_tx_typical
catch {onfinish stop}

delete wave *
add wave -divider "clock / reset"
add wave /tb_i2s_tx_typical/clk /tb_i2s_tx_typical/rst
add wave -divider "I2S timing (from clkgen)"
add wave /tb_i2s_tx_typical/bclk /tb_i2s_tx_typical/ws
add wave -radix unsigned /tb_i2s_tx_typical/bit_cnt
add wave /tb_i2s_tx_typical/fall_en
add wave -divider "TX input"
add wave /tb_i2s_tx_typical/frame_tick
add wave -radix hex /tb_i2s_tx_typical/sample_in
add wave -divider "inside i2s_tx"
add wave -radix hex /tb_i2s_tx_typical/dut/out24
add wave -radix hex /tb_i2s_tx_typical/dut/word32
add wave -radix hex /tb_i2s_tx_typical/dut/sr
add wave -divider "TX output"
add wave /tb_i2s_tx_typical/din
add wave -divider "what the DAC captured"
add wave -radix hex /tb_i2s_tx_typical/dac_l /tb_i2s_tx_typical/dac_r /tb_i2s_tx_typical/exp_cur

run -all
wave zoom full
