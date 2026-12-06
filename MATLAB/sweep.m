clear; clc; close all;

% Dock all figures into a single tabbed window
set(0, 'DefaultFigureWindowStyle', 'docked');

% 1. System & Simulation Parameters
fs = 16000;
duration = 10;             % 0.5s allows multiple speech/silence cycles for convergence
N = fs * duration;
n = (0:N-1)';

K2_list = [2 4 8 16 32 64];
num_k1  = length(K2_list);

imp_matrix     = zeros(8, num_k1);   % Rows = Scenarios 1..8, Cols = K1 values
out_snr_matrix = zeros(8, num_k1);

K1 = 32;
%K2 = 6;                     % Filter 2 (Crosstalk Canceller) order
mu1_nlms = 0.0065;                 % Filter 1 step-size
mu2_nlms = 0.005;                 % Filter 2 step-size
eps_reg  = 0.065;            % Regularization to prevent division by zero
eps_reg1 = 0.05;
eps_reg2 = 0.25;

rng(42);

% 2. Generate Bursty Clean Speech s[n]
env = 0.7 + 0.3 * sin(2 * pi * 7 * n / fs) + 0.15 * sin(2 * pi * 13 * n / fs);
% Fixed 0.2s syllable cycle (100ms speech, 100ms pause) independent of total duration!
% periodic speech mask 
cycle_pos = mod(n / fs, 0.20);
speech_mask = (cycle_pos >= 0.04) & (cycle_pos <= 0.14);

%{
speech_mask = (n > round(0.08*N) & n < round(0.18*N)) | ...
               (n > round(0.24*N) & n < round(0.36*N)) | ...
               (n > round(0.43*N) & n < round(0.55*N)) | ...
               (n > round(0.62*N) & n < round(0.75*N)) | ...
               (n > round(0.82*N) & n < round(0.94*N));
%}

env = env .* speech_mask;

s = 0.5 * env .* (sin(2*pi*220*n/fs) + 0.6*sin(2*pi*440*n/fs) + ...
                  0.35*sin(2*pi*660*n/fs) + 0.15*sin(2*pi*880*n/fs));
s_delayed = [0; s(1:end-1)]; % 1-sample acoustic travel delay to reference mic

room_path = [0.8; -0.4; 0.25; -0.15; 0.1; -0.08; 0.06; -0.04; 0.2; 0.3; 0.4 ; 0.5 ; 0.6 ; 0.35; 0.15; 0.25; 0.1;]; % Length = 8

% 3. Generate the 8 Noise/Interference Scenarios
scenarios = {
    '1. Broadband White Noise', ...
    '2. Narrowband Hum (1 kHz)', ...
    '3. Other Person Talking', ...
    '4. Uncorrelated Mic Noise', ...
    '5. Speech Crosstalk (Leak)', ...
    '6. Combined Realistic Mix',...
    '7. Moving person in different Places',...
    '8. Realistic simulation'
};

X_all = zeros(N, 8);
D_all = zeros(N, 8);

% Scenario 1: Correlated Broadband White Noise
noise_bb = 0.4 * randn(N, 1);
X_all(:,1) = noise_bb;
D_all(:,1) = s + filter(room_path, 1, noise_bb);

% Scenario 2: Narrowband Interference (1000 Hz Hum)
noise_nb = 0.5 * sin(2 * pi * 1000 * n / fs);
X_all(:,2) = noise_nb;
D_all(:,2) = s + filter(room_path, 1, noise_nb);

% Scenario 3: Another Person Talking Nearby (External Interference)
other_voice = 0.5 * (sin(2*pi*250*n/fs) + 0.5*sin(2*pi*750*n/fs)) .* abs(sin(2*pi*3.5*n/fs));
X_all(:,3) = other_voice;
D_all(:,3) = s + filter(room_path, 1, other_voice);

% Scenario 4: Uncorrelated Internal Thermal Noise (Reference mic hears almost nothing)
X_all(:,4) = 0.05 * randn(N, 1);
D_all(:,4) = s + 0.35 * randn(N, 1);

% Scenario 5: Speech Crosstalk ( delayed voice leaks into Reference Mic)
% Add realistic unvoiced consonant energy so s[n] is persistently exciting across all frequencies
consonants = 0.08 * env .* filter([1 -0.85], 1, randn(N, 1));
s5 = s + consonants;
s_delayed5 = [0; s5(1:end-1)];
leak_path = [0.25; -0.10; 0.04];   % Direct leak + 2 nearby bounces 

X_all(:,5) = noise_bb + filter(leak_path, 1 , s_delayed5);
D_all(:,5) = s5  + filter(room_path, 1, noise_bb);

% Scenario 6: Realistic Mix (Broadband + 1kHz Hum + Other Person + Crosstalk + Thermal)
ext_mix = 0.3 * noise_bb + 0.25 * noise_nb + 0.35 * other_voice;
X_all(:,6) = ext_mix + filter(leak_path, 1 , s_delayed);
D_all(:,6) = s + filter(room_path, 1, ext_mix) + 0.05 * randn(N, 1);

% Scenario 7: Moving person & Changing Environment (Time-Varying Channel)
% First half (0 to 0.5s): Indoor office, facing forward
room_path_1 = [0.8; -0.4; 0.25; -0.15; 0.1; -0.08; 0.06; -0.04];
leak_path_1 = [0.25; -0.12; 0.05];
% Second half (0.5s to end): User turns head / walks near window (new reflections & louder noise)
room_path_2 = [0.55; 0.35; -0.30; 0.20; -0.12; 0.09; -0.05; 0.03];
leak_path_2 = [0.35; 0.10; -0.08];
half = round(N/2);
noise_dyn = [0.3 * noise_bb(1:half); 0.5 * noise_bb(half+1:end) + 0.2 * noise_nb(half+1:end)];
% Filter each half with its respective acoustic path (smooth crossfade avoids click)
d_noise_1 = filter(room_path_1, 1, noise_dyn(1:half));
d_noise_2 = filter(room_path_2, 1, noise_dyn(half+1:end));

x_leak_1  = filter(leak_path_1, 1, s_delayed(1:half));
x_leak_2  = filter(leak_path_2, 1, s_delayed(half+1:end));

X_all(:,7) = noise_dyn + [x_leak_1; x_leak_2];
D_all(:,7) = s + [d_noise_1; d_noise_2];

% scenario 8 (realistic speech + echoes + crosstalk)
lead_samples = round(0.5 * fs);   % 0.5s initial silence for w1 & VAD warmup
s8_body = 0.25 * load_and_prep('speech.wav', fs, N - lead_samples);
s8 = [zeros(lead_samples, 1); s8_body];

% Echoes on Primary Mic (2 walls)
d1 = round(0.030 * fs);           % 30 ms echo
d2 = round(0.065 * fs);           % 65 ms echo
echo_path = zeros(d2 + 1, 1);
echo_path(1)      = 1.0;
echo_path(d1 + 1) = 0.35;
echo_path(d2 + 1) = 0.18;
s8_with_echo = filter(echo_path, 1, s8);

% Crosstalk on Reference Mic 
mic_delay = 3;                    % 3-sample travel delay
s8_delayed = [zeros(mic_delay, 1); s8(1:end-mic_delay)];
leak_path8 = [0.40; -0.18; 0.09; -0.04];
crosstalk8 = filter(leak_path8, 1, s8_delayed);

% --- External Noise ---
street_noise8  = 0.20 * load_and_prep('street.wav', fs, N);
nearby_talker8 = 0.15 * load_and_prep('nearby_talker.wav', fs, N);
ext_noise8     = street_noise8 + nearby_talker8;

X_all(:, 8) = ext_noise8 + crosstalk8;
D_all(:, 8) = s8_with_echo + filter(room_path, 1, ext_noise8) + 0.01 * randn(N, 1);

% 4. Run Dual-Filter ANC & Create Tabbed Figures
warmup_samples = round(0.5 * fs);   % Always skip the first 0.5s of convergence
steady_idx = warmup_samples:N;
%steady_idx = round(N/2):N;   % choose stedy state time 
%metric_idx = steady_idx(speech_mask(steady_idx));

t_sec = n / fs;

case_names  = scenarios';
input_snr   = zeros(8, 1);
improvement = zeros(8, 1);
output_snr  = zeros(8, 1);



%% Filters Mechanism
%  We need filter 1 to learn during silence 
% filter 2 to learn during talking 
% Both gives an output all the time 
% Realistic Blind VAD State Variables 

for k_idx = 1:num_k1
    K2 = K2_list(k_idx);

    for sc = 1:8
        x = X_all(:, sc);
        d = D_all(:, sc);

        w1     = zeros(K1, 1);
        w2     = zeros(K2, 1);
        buf_x  = zeros(K1, 1);
        buf_e1 = zeros(K2 + 2, 1);   % +2 for decorrelation delay

        e1 = zeros(N, 1);
        e2 = zeros(N, 1);

        % Blind VAD state variables
        P_d  = 1e-4;  P_x  = 1e-4;  P_e1 = 1e-4;
        R_bg = 1.0;   P_e1_floor = 1e-3;  P_x_bg = 1e-4;
        vad_hangover = 0;
        talking      = false;
        warmup_vad   = 256;

        for i = 1:N
            u2 = buf_e1(3:end);
            u1_pre = [x(i); buf_x(1:end-1)];
            e1_curr = d(i) - (w1' * u1_pre);

            P_d  = 0.985 * P_d  + 0.015 * (d(i)^2);
            P_x  = 0.985 * P_x  + 0.015 * (x(i)^2);
            P_e1 = 0.985 * P_e1 + 0.015 * (e1_curr^2);

            ratio_dx = P_d / (P_x + 1e-6);
            if ~talking
                P_e1_floor = 0.995 * P_e1_floor + 0.005 * P_e1;
                P_x_bg     = 0.995 * P_x_bg     + 0.005 * P_x;
            end

            if P_x > 2.0 * P_x_bg
                speech_detected = (i > warmup_vad) && (P_e1 > 2.5 * P_e1_floor) && (ratio_dx > 2.2 * R_bg);
            else
                speech_detected = (i > warmup_vad) && (P_e1 > 2.5 * P_e1_floor) && ...
                                  ((ratio_dx > 1.35 * R_bg) || (P_e1 > 4.0 * P_e1_floor));
            end

            if speech_detected
                vad_hangover = 350;
            elseif vad_hangover > 0
                vad_hangover = vad_hangover - 1;
            end
            talking = (vad_hangover > 0);

            if talking
                e2(i) = x(i) - (w2' * u2);
                u1    = [e2(i); buf_x(1:end-1)];
                e1(i) = d(i) - (w1' * u1);

                norm2 = eps_reg2 + (u2' * u2);
                w2    = w2 + (mu2_nlms / norm2) * e2(i) * u2;
                if norm(w2) > 1.2
                    w2 = w2 * (1.2 / norm(w2));
                end
            else
                e2(i) = x(i);
                u1    = [e2(i); buf_x(1:end-1)];
                e1(i) = d(i) - (w1' * u1);

                norm1 = eps_reg1 + (u1' * u1);
                w1    = w1 + (mu1_nlms / norm1) * e1(i) * u1;

                R_bg  = 0.995 * R_bg + 0.005 * ratio_dx;
            end

            buf_e1 = [e1(i); buf_e1(1:end-1)];
            buf_x  = [e2(i); buf_x(1:end-1)];
        end

        % Score SNR
        if sc == 8
            s_ref = s8_with_echo;
            curr_mask = abs(s8) > 0.02;
        elseif sc == 5
            s_ref = s5;
            curr_mask = speech_mask;
        else
            s_ref = s;
            curr_mask = speech_mask;
        end
        metric_idx = steady_idx(curr_mask(steady_idx));
        desired    = s_ref(metric_idx);

        sig_pow   = mean(desired.^2);
        in_n_pow  = mean((d(metric_idx)  - desired).^2);
        out_n_pow = mean((e1(metric_idx) - desired).^2);
        floor_pow = 1e-12 * sig_pow;

        in_snr  = 10 * log10(sig_pow / max(in_n_pow,  floor_pow));
        out_snr = 10 * log10(sig_pow / max(out_n_pow, floor_pow));

        out_snr_matrix(sc, k_idx) = out_snr;
        imp_matrix(sc, k_idx)     = out_snr - in_snr;
    end
end

% 3. Display Results Table & Sweep Curves
col_names = compose('K1_%d', K2_list);
sweep_table = array2table(round(imp_matrix, 2), ...
    'VariableNames', col_names, ...
    'RowNames', scenarios);
disp('=== SNR Improvement (dB) Across K1 ===');
disp(sweep_table);

figure('Name', 'Sweep: Filter 1 Order (K1)', 'NumberTitle', 'off');
plot(K2_list, imp_matrix', '-o', 'LineWidth', 1.4, 'MarkerSize', 6);
xlabel('Filter 1 Order (K1)');
ylabel('SNR Improvement (dB)');
title('SNR Improvement vs. K1 Across All 8 Scenarios');
xticks(K2_list);
legend(scenarios, 'Location', 'bestoutside');
grid on;


% 5. Display Formatted Column Output in Command Window
results_table = table(case_names, ...
                      round(input_snr, 2), ...
                      round(improvement, 2), ...
                      round(output_snr, 2), ...
                      'VariableNames', {'Case_Name', 'Input_SNR_dB', 'Improvement_dB', 'Output_SNR_dB'});

disp(' ');
disp(results_table);

% Reset default figure style back to normal for future scripts
set(0, 'DefaultFigureWindowStyle', 'normal');


%% Functions
function y = load_and_prep(filename, fs_target, N_target)
    [raw, fs_orig] = audioread(filename);
    if size(raw, 2) > 1
        raw = mean(raw, 2); % Convert stereo to mono
    end
    if fs_orig ~= fs_target
        raw = resample(raw, fs_target, fs_orig);
    end
    % Loop if too short, trim if too long
    if length(raw) < N_target
        raw = repmat(raw, ceil(N_target / length(raw)), 1);
    end
    y = raw(1:N_target);
    y = y / (rms(y) + 1e-9); % Normalize RMS to 1 for easy SNR scaling
end