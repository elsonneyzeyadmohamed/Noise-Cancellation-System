%% plot_anc_results.m
% Compare primary mic (d) vs FPGA ANC enhanced output (e1)
% Run after: py record_audio.py COM4 my_test

clear; clc; close all;

prefix = 'my_test';
audio_dir = fullfile(fileparts(mfilename('fullpath')), '..', 'results', 'audio');
d_file  = fullfile(audio_dir, [prefix '_d_raw.wav']);
e1_file = fullfile(audio_dir, [prefix '_e1_raw.wav']);

[d, fs_d]   = audioread(d_file);
[e1, fs_e1] = audioread(e1_file);

assert(fs_d == fs_e1, 'Sample rates do not match!');
fs = fs_d;
N  = min(length(d), length(e1));
d  = d(1:N);
e1 = e1(1:N);
t  = (0:N-1).' / fs;

%% Overall metrics
rms_d  = rms(d);
rms_e1 = rms(e1);
att_db = 20 * log10(rms_d / (rms_e1 + eps));
fprintf('=== FPGA ANC Results (%s) ===\n', prefix);
fprintf('Sample rate : %d Hz, Duration : %.2f s (%d samples)\n', fs, N/fs, N);
fprintf('RMS(d)      : %.5f\n', rms_d);
fprintf('RMS(e1)     : %.5f\n', rms_e1);
fprintf('Overall Attenuation (d -> e1): %.2f dB\n', att_db);

%% Windowed RMS & Noise Reduction over time (100 ms frames)
win_len = round(0.100 * fs);
num_win = floor(N / win_len);
t_win   = ((0:num_win-1) + 0.5) * (win_len / fs);
rms_d_w  = zeros(num_win, 1);
rms_e1_w = zeros(num_win, 1);
for k = 1:num_win
    idx = (k-1)*win_len + (1:win_len);
    rms_d_w(k)  = rms(d(idx));
    rms_e1_w(k) = rms(e1(idx));
end
nr_db_w = 20 * log10((rms_d_w + 1e-9) ./ (rms_e1_w + 1e-9));

%% Figure 1: Time-domain, Windowed Attenuation, and PSD
figure('Name', 'FPGA ANC Performance', 'Color', 'w', 'Position', [100 100 1100 800]);

subplot(3,1,1);
plot(t, d, 'Color', [0.7 0.7 0.7], 'DisplayName', 'Primary Mic (d)'); hold on;
plot(t, e1, 'Color', [0.0 0.45 0.74], 'DisplayName', 'ANC Output (e1)');
grid on; xlabel('Time (s)'); ylabel('Amplitude (norm)');
title(sprintf('Time-Domain Comparison (Overall Attenuation: %.2f dB)', att_db));
legend('Location', 'northeast');
xlim([0 t(end)]);

subplot(3,1,2);
plot(t_win, nr_db_w, 'LineWidth', 1.5, 'Color', [0.13 0.55 0.13]); hold on;
yline(0, '--k');
grid on; xlabel('Time (s)'); ylabel('Enhancement (dB)');
title('Short-Time Noise Reduction / Attenuation (100 ms windows, > 0 dB = noise cancelled)');
xlim([0 t(end)]);

subplot(3,1,3);
nfft = 2048;
[Pd, f]  = pwelch(d,  hanning(nfft), nfft/2, nfft, fs);
[Pe1, ~] = pwelch(e1, hanning(nfft), nfft/2, nfft, fs);
plot(f, 10*log10(Pd + 1e-12),  'Color', [0.5 0.5 0.5], 'LineWidth', 1.2, 'DisplayName', 'd (Noisy Input)'); hold on;
plot(f, 10*log10(Pe1 + 1e-12), 'Color', [0.0 0.45 0.74], 'LineWidth', 1.2, 'DisplayName', 'e1 (ANC Output)');
grid on; xlabel('Frequency (Hz)'); ylabel('PSD (dB/Hz)');
title('Power Spectral Density (d vs e1)');
legend('Location', 'northeast');
xlim([0 fs/2]);

%% Figure 2: Spectrograms (d vs e1)
figure('Name', 'FPGA ANC Spectrograms', 'Color', 'w', 'Position', [150 150 1100 600]);

subplot(2,1,1);
spectrogram(d, hanning(512), 256, 512, fs, 'yaxis');
title('Spectrogram: Primary Mic d (Noisy Input)');
clim([-90 -20]);

subplot(2,1,2);
spectrogram(e1, hanning(512), 256, 512, fs, 'yaxis');
title('Spectrogram: ANC Output e1 (Enhanced)');
clim([-90 -20]);
