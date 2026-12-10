quit -sim
if {[file exists work]} { vdel -lib work -all }
vlib work
vmap work work
vlog -sv +acc reset_sync.v i2s_clkgen.v i2s_rx.v tb_i2s_rx_typical.v
vsim -t 1ps -voptargs=+acc work.tb_i2s_rx_typical
catch {onfinish stop}

delete wave *
add wave -divider "clock / reset"
add wave /tb_i2s_rx_typical/clk /tb_i2s_rx_typical/rst
add wave -divider "I2S bus (from clkgen / mics)"
add wave /tb_i2s_rx_typical/bclk /tb_i2s_rx_typical/ws
add wave -radix unsigned /tb_i2s_rx_typical/bit_cnt
add wave /tb_i2s_rx_typical/rise_en
add wave -radix hex /tb_i2s_rx_typical/d_word /tb_i2s_rx_typical/x_word
add wave /tb_i2s_rx_typical/sd
add wave -divider "inside i2s_rx"
add wave -radix hex /tb_i2s_rx_typical/dut/sr
add wave /tb_i2s_rx_typical/dut/seen_ws1 /tb_i2s_rx_typical/dut/aligned /tb_i2s_rx_typical/dut/left_ok
add wave -radix unsigned /tb_i2s_rx_typical/dut/frame_cnt
add wave -radix hex /tb_i2s_rx_typical/dut/d_hold
add wave -divider "RX outputs"
add wave /tb_i2s_rx_typical/sample_valid
add wave -radix hex /tb_i2s_rx_typical/d_q /tb_i2s_rx_typical/x_q
add wave -radix decimal /tb_i2s_rx_typical/d_q /tb_i2s_rx_typical/x_q

run -all
wave zoom full
