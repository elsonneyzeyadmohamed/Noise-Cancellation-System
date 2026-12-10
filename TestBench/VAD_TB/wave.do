
# ============================================================
# VAD waveform setup - ModelSim / QuestaSim
# Testbench : tb_vad
# DUT 0     : u_ser (MULT_MODE=0, serial)
# DUT 1     : u_par (MULT_MODE=1, parallel)
# ============================================================

quietly WaveActivateNextPane {} 0

# ------------------------------------------------------------
# 1. Clock, reset and handshake
# ------------------------------------------------------------
add wave -divider "Clock, Reset & Control"
add wave -color Yellow /tb_vad/clk
add wave -color Red /tb_vad/rst_n
add wave -color Orange /tb_vad/soft_rst
add wave -color Cyan /tb_vad/en

add wave -color Green /tb_vad/s_busy
add wave -color Green /tb_vad/s_done
add wave -color Magenta /tb_vad/p_busy
add wave -color Magenta /tb_vad/p_done

# ------------------------------------------------------------
# 2. Audio inputs
# ------------------------------------------------------------
add wave -divider "Audio Inputs - Signed Q3.13"
add wave -radix decimal /tb_vad/d_q
add wave -radix decimal /tb_vad/x_q
add wave -radix decimal /tb_vad/e1_curr

# ------------------------------------------------------------
# 3. Configuration inputs
# ------------------------------------------------------------
add wave -divider "VAD Configuration"
add wave -radix unsigned /tb_vad/cfg_hang_reload
add wave -radix unsigned /tb_vad/cfg_floor_min
add wave /tb_vad/force_vad_en
add wave /tb_vad/force_vad_val

# ------------------------------------------------------------
# 4. VAD outputs - Serial and Parallel comparison
# ------------------------------------------------------------
add wave -divider "VAD Outputs - Serial vs Parallel"

add wave /tb_vad/s_sd
add wave /tb_vad/p_sd

add wave /tb_vad/s_tk
add wave /tb_vad/p_tk

add wave /tb_vad/s_tq
add wave /tb_vad/p_tq

add wave -radix unsigned /tb_vad/s_pd
add wave -radix unsigned /tb_vad/p_pd

add wave -radix unsigned /tb_vad/s_px
add wave -radix unsigned /tb_vad/p_px

add wave -radix unsigned /tb_vad/s_pe1
add wave -radix unsigned /tb_vad/p_pe1

add wave -radix unsigned /tb_vad/s_pef
add wave -radix unsigned /tb_vad/p_pef

# ------------------------------------------------------------
# 5. Serial DUT - FSM and multiplier control
# ------------------------------------------------------------
add wave -divider "SERIAL DUT - FSM & Multiplier"

add wave -radix unsigned /tb_vad/u_ser/st
add wave /tb_vad/u_ser/busy
add wave /tb_vad/u_ser/done

add wave /tb_vad/u_ser/mstart
add wave /tb_vad/u_ser/mdone

add wave -radix unsigned /tb_vad/u_ser/ma
add wave -radix unsigned /tb_vad/u_ser/mb
add wave -radix unsigned /tb_vad/u_ser/mp

# ------------------------------------------------------------
# 6. Serial DUT - Captured samples and squares
# ------------------------------------------------------------
add wave -divider "SERIAL DUT - Samples & Squares"

add wave -radix decimal /tb_vad/u_ser/d_r
add wave -radix decimal /tb_vad/u_ser/x_r
add wave -radix decimal /tb_vad/u_ser/e_r

add wave -radix unsigned /tb_vad/u_ser/abs_d
add wave -radix unsigned /tb_vad/u_ser/abs_x
add wave -radix unsigned /tb_vad/u_ser/abs_e

add wave -radix unsigned /tb_vad/u_ser/v_d_r
add wave -radix unsigned /tb_vad/u_ser/v_x_r
add wave -radix unsigned /tb_vad/u_ser/v_e_r

# ------------------------------------------------------------
# 7. Serial DUT - Fast power and EMA calculations
# ------------------------------------------------------------
add wave -divider "SERIAL DUT - Fast Power & EMA"

add wave -radix unsigned /tb_vad/u_ser/p_d_q
add wave -radix unsigned /tb_vad/u_ser/p_x_q
add wave -radix unsigned /tb_vad/u_ser/p_e1_q

add wave -radix unsigned /tb_vad/u_ser/p_d_c
add wave -radix unsigned /tb_vad/u_ser/p_x_c
add wave -radix unsigned /tb_vad/u_ser/p_e1_c

add wave -radix unsigned /tb_vad/u_ser/p_d_n_r
add wave -radix unsigned /tb_vad/u_ser/p_x_n_r
add wave -radix unsigned /tb_vad/u_ser/p_e1_n_r

# ------------------------------------------------------------
# 8. Serial DUT - Background and floor estimates
# ------------------------------------------------------------
add wave -divider "SERIAL DUT - Background & Noise Floor"

add wave -radix unsigned /tb_vad/u_ser/p_d_bg_q
add wave -radix unsigned /tb_vad/u_ser/p_x_bg_q
add wave -radix unsigned /tb_vad/u_ser/p_e1_floor_q

add wave -radix unsigned /tb_vad/u_ser/bgd_c
add wave -radix unsigned /tb_vad/u_ser/bgx_c
add wave -radix unsigned /tb_vad/u_ser/fl_c

add wave -radix unsigned /tb_vad/u_ser/bgd_n_r
add wave -radix unsigned /tb_vad/u_ser/bgx_n_r
add wave -radix unsigned /tb_vad/u_ser/fl_n_r

# ------------------------------------------------------------
# 9. Serial DUT - Cross products and speech decision
# ------------------------------------------------------------
add wave -divider "SERIAL DUT - Cross Products"

add wave -radix unsigned /tb_vad/u_ser/lhs_r
add wave -radix unsigned /tb_vad/u_ser/rhs_r

add wave -divider "SERIAL DUT - Speech Decision"

add wave /tb_vad/u_ser/warm_done
add wave /tb_vad/u_ser/cond_a
add wave /tb_vad/u_ser/px_high
add wave /tb_vad/u_ser/ratio_hi
add wave /tb_vad/u_ser/ratio_lo
add wave /tb_vad/u_ser/e1_hi
add wave /tb_vad/u_ser/ratio_ok
add wave /tb_vad/u_ser/sd_c

# ------------------------------------------------------------
# 10. Serial DUT - Hangover and talking
# ------------------------------------------------------------
add wave -divider "SERIAL DUT - Hangover"

add wave -radix unsigned /tb_vad/u_ser/hang_q
add wave -radix unsigned /tb_vad/u_ser/hang_n
add wave -radix unsigned /tb_vad/u_ser/hang_rl_r

add wave /tb_vad/u_ser/talking_q_r
add wave /tb_vad/u_ser/talking_vad
add wave /tb_vad/u_ser/talking_c

# ------------------------------------------------------------
# 11. Parallel DUT - FSM and multiplier control
# ------------------------------------------------------------
add wave -divider "PARALLEL DUT - FSM & Multiplier"

add wave -radix unsigned /tb_vad/u_par/st
add wave /tb_vad/u_par/busy
add wave /tb_vad/u_par/done

add wave /tb_vad/u_par/mstart
add wave /tb_vad/u_par/mdone

add wave -radix unsigned /tb_vad/u_par/ma
add wave -radix unsigned /tb_vad/u_par/mb
add wave -radix unsigned /tb_vad/u_par/mp

# ------------------------------------------------------------
# 12. Parallel DUT - Main decision signals
# ------------------------------------------------------------
add wave -divider "PARALLEL DUT - Speech Decision"

add wave /tb_vad/u_par/warm_done
add wave /tb_vad/u_par/cond_a
add wave /tb_vad/u_par/px_high
add wave /tb_vad/u_par/ratio_hi
add wave /tb_vad/u_par/ratio_lo
add wave /tb_vad/u_par/e1_hi
add wave /tb_vad/u_par/ratio_ok
add wave /tb_vad/u_par/sd_c

add wave -radix unsigned /tb_vad/u_par/hang_q
add wave -radix unsigned /tb_vad/u_par/hang_n

# ------------------------------------------------------------
# 13. Testbench progress and latency
# ------------------------------------------------------------
add wave -divider "Testbench Progress"

add wave -radix unsigned /tb_vad/nsamp
add wave -radix unsigned /tb_vad/errors
add wave -radix unsigned /tb_vad/max_lat_s
add wave -radix unsigned /tb_vad/max_lat_p
add wave -radix unsigned /tb_vad/cnt_sd
add wave -radix unsigned /tb_vad/cnt_tk

# ------------------------------------------------------------
# 14. Display settings
# ------------------------------------------------------------
configure wave -namecolwidth 260
configure wave -valuecolwidth 120
configure wave -justifyvalue left
configure wave -signalnamewidth 1
configure wave -timeline 1
configure wave -timelineunits ns

update
