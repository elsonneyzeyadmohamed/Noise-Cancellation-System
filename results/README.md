# Hardware and Audio Results

This folder contains the microphone/FPGA recordings supplied with the project. The eight `my_test_*` and `dig_speech_*` files are mono, 16-bit PCM at 16,276 Hz and approximately 10 seconds long. `d` is the primary microphone signal; `e1` is the ANC output. `raw` files preserve the recorded levels, while `norm` files are separately normalized versions.

## Hardware

![Cyclone IV FPGA board](../docs/images/hardware-fpga-board.png)

![Dual microphone module](../docs/images/hardware-dual-mic-module.png)

![Connected hardware setup](../docs/images/hardware-assembled-system.png)

## MATLAB analysis: `my_test_d_raw.wav` vs `my_test_e1_raw.wav`

![MATLAB time-domain, windowed attenuation, and power spectrum comparison](../docs/images/matlab-my_test-raw-analysis.png)

The supplied MATLAB figure reports **1.21 dB overall attenuation** from the primary microphone signal `d` to ANC output `e1`. Recomputing the RMS ratio from the included raw WAV pair gives 1.214 dB (RMS 0.06950 for `d`, 0.06044 for `e1`). The 100 ms windows show that improvement varies over time and includes a few windows below 0 dB. The plotted power spectra also show frequency-dependent changes; this result should be read as an attenuation measurement for this recording, not as proof that every noise component or speech band is improved.

Run [`MATLAB/plot_anc_results.m`](../MATLAB/plot_anc_results.m) from MATLAB to recreate the comparison figure. The script reads the raw pair from `results/audio/`.

## Audio files

| File | Description |
| --- | --- |
| [`my_test_d_raw.wav`](audio/my_test_d_raw.wav) | Recorded primary microphone input, raw level |
| [`my_test_e1_raw.wav`](audio/my_test_e1_raw.wav) | ANC output paired with `my_test_d_raw.wav` |
| [`my_test_d_norm.wav`](audio/my_test_d_norm.wav) | Primary input, normalized version |
| [`my_test_e1_norm.wav`](audio/my_test_e1_norm.wav) | ANC output, normalized version |
| [`dig_speech_d_raw.wav`](audio/dig_speech_d_raw.wav) | Digital test primary input, raw level |
| [`dig_speech_e1_raw.wav`](audio/dig_speech_e1_raw.wav) | Digital test ANC output, raw level |
| [`dig_speech_d_norm.wav`](audio/dig_speech_d_norm.wav) | Digital test primary input, normalized version |
| [`dig_speech_e1_norm.wav`](audio/dig_speech_e1_norm.wav) | Digital test ANC output, normalized version |
| [`your_clean_voice.ogg`](audio/your_clean_voice.ogg) | Clean voice audio; supplied file contained Ogg/Opus data despite its `.wav` extension, so it is stored with the matching `.ogg` extension |
