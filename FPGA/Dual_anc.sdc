create_clock -name clk -period 20.000 [get_ports clk]
derive_clock_uncertainty

# Async inputs / slow IOs
set_false_path -from [get_ports {rst_n btn_sel_n mic_sd}]
set_false_path -to   [get_ports {i2s_bclk i2s_ws dac_din uart_txd led_talking led_e1 led_clip}]
