clear; clc; close all;

% Dock all figures into a single tabbed window
set(0, 'DefaultFigureWindowStyle', 'docked');

% 1. System & Simulation Parameters
fs = 16000;
duration = 10;             % 0.5s allows multiple speech/silence cycles for convergence
N = fs * duration;
n = (0:N-1)';

K1 = 20;                     % Filter 1 (Noise Canceller) order
K2 = 12;                     % Filter 2 (Crosstalk Canceller) order
mu1_nlms = 0.05;                 % Filter 1 step-size
mu2_nlms = 0.005;                 % Filter 2 step-size
eps_reg  = 0.25;            % Regularization to prevent division by zero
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

% Passive decaying room path (17 taps, realistic reflections)
room_path = [0.8; -0.4; 0.25; -0.15; 0.1; -0.08; 0.06; -0.04; ...
             0.03; -0.025; 0.02; -0.015; 0.01; -0.008; 0.006; -0.004; 0.002];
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
% Realistic crosstalk leak path (attenuated by distance to ref mic)
leak_path = [0.25; -0.12; 0.06; -0.03; 0.015; -0.008; 0.004; -0.002];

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
s8_body = 0.25 * load_and_prep('speech2.wav', fs, N - lead_samples);
s8 = [zeros(lead_samples, 1); s8_body];

% Echoes on Primary Mic (2 walls)
d1 = round(0.030 * fs);           % 30 ms echo
d2 = round(0.065 * fs);           % 65 ms echo
echo_path = zeros(d2 + 1, 1);
echo_path(1)      = 1.0;
echo_path(d1 + 1) = 0.35;
echo_path(d2 + 1) = 0.18;
s8_with_echo = s8;

% Crosstalk on Reference Mic 
mic_delay = 3;                    % 3-sample travel delay
s8_delayed = [zeros(mic_delay, 1); s8(1:end-mic_delay)];
leak_path8 = [0.40; -0.18; 0.09; -0.04];
crosstalk8 = filter(leak_path8, 1, s8_delayed);

% --- External Noise ---
street_noise8  = 0.20 * load_and_prep('street2.wav', fs, N);
nearby_talker8 = 0.15 * load_and_prep('nearby_talker.wav', fs, N);
ext_noise8     = street_noise8 ;%+ nearby_talker8;

X_all(:, 8) = ext_noise8 + crosstalk8 ;
D_all(:, 8) = s8 + filter(room_path, 1, ext_noise8) + 0.01 * randn(N, 1);

%scenario 9 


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

%% Stage 1 (HW-Friendly Float) + Stage 2 (Dynamic Range Profiler)
mu1_hw   = 2^-4;    % 0.0625 (matches 0.05)
mu2_hw   = 2^-8;    % 0.00390625 (matches 0.005)
eps_reg1 = 2^-4;    % 0.0625    (matches 0.05)
eps_reg2 = 2^-2;    % 0.25      (exact match to 0.25)

% Track global max(abs(.)) across all 8 scenarios for Stage 2 bit-width sizing
peak = struct('d', 0, 'x', 0, 'e1', 0, 'e2', 0, ...
              'w1', 0, 'w2', 0, 'y1', 0, 'y2', 0, ...
              'norm1', 0, 'norm2', 0, 'P_d', 0, 'P_x', 0, 'P_e1', 0);

% Track the actual minimum value of every profiled signal across all scenarios
minval = struct('d', Inf, 'x', Inf, 'e1', Inf, 'e2', Inf, ...
                'w1', Inf, 'w2', Inf, 'y1', Inf, 'y2', Inf, ...
                'norm1', Inf, 'norm2', Inf, 'P_d', Inf, 'P_x', Inf, 'P_e1', Inf);

for sc = 1:8
    x = X_all(:, sc);
    d = D_all(:, sc);

    w1     = zeros(K1, 1);
    w2     = zeros(K2, 1);
    buf_x  = zeros(K1, 1);
    buf_e1 = zeros(K2, 1);

    e1 = zeros(N, 1);
    e2 = zeros(N, 1);

    % Division-Free VAD State Variables
    P_d        = 2^-12;
    P_x        = 2^-12;
    P_e1       = 2^-12;
    P_d_bg     = 2^-12;
    P_x_bg     = 2^-12;
    P_e1_floor = 2^-10;

    vad_hangover = 0;
    talking      = false;
    warmup_vad   = 256;

    for i = 1:N
        u2      = buf_e1(:);
        u1_pre  = [x(i); buf_x(1:end-1)];
        y1_pre  = w1' * u1_pre;
        e1_curr = d(i) - y1_pre;

        % 1. Power-of-2 Fast EMA (alpha = 2^-6)
        P_d  = P_d  + (d(i)^2      - P_d)  * 2^-6;  
        P_x  = P_x  + (x(i)^2      - P_x)  * 2^-6;
        P_e1 = P_e1 + (e1_curr^2   - P_e1) * 2^-6;

        % 2. Power-of-2 Slow EMA during silence (beta = 2^-8)
        if ~talking
            P_e1_floor = max(P_e1_floor + (P_e1 - P_e1_floor) * 2^-8, 2^-14);
            P_x_bg     = max(P_x_bg     + (P_x  - P_x_bg)     * 2^-8, 2^-14);
            P_d_bg     = max(P_d_bg     + (P_d  - P_d_bg)     * 2^-8, 2^-14);
        end

        % 3. Division-Free VAD (Cross-Multiplication)
        lhs_ratio = P_d * P_x_bg;
        rhs_ratio = P_x * P_d_bg;

        if P_x > 2.0 * P_x_bg
            speech_detected = (i > warmup_vad) && (P_e1 > 2.5 * P_e1_floor) && (lhs_ratio > 2.25 * rhs_ratio);
        else
            speech_detected = (i > warmup_vad) && (P_e1 > 2.5 * P_e1_floor) && ...
                              ((lhs_ratio > 1.375 * rhs_ratio) || (P_e1 > 4.0 * P_e1_floor));
        end

        if speech_detected
            vad_hangover = 256;
        elseif vad_hangover > 0
            vad_hangover = vad_hangover - 1;
        end
        talking = (vad_hangover > 0);

        % 4. Dual-Filter Adaptation (Power-of-2 NLMS Normalization)
        if talking
            y2_val = w2' * u2;
            e2(i)  = x(i) - y2_val;
            u1     = [e2(i); buf_x(1:end-1)];
            y1_val = w1' * u1;
            e1(i)  = d(i) - y1_val;

            norm2  = eps_reg2 + (u2' * u2);
            shift2 = ceil(log2(norm2));          % Leading-one bit position
            w2     = w2 + (mu2_hw * 2^(-shift2)) * e2(i) * u2;

            % Safety clamp for loop stability
            if norm(w2) > 0.8
                w2 = w2 * (0.8 / norm(w2));
            end
        else
            y2_val = 0;
            e2(i)  = x(i);
            u1     = [e2(i); buf_x(1:end-1)];
            y1_val = w1' * u1;
            e1(i)  = d(i) - y1_val;

            norm1  = eps_reg1 + (u1' * u1);
            shift1 = ceil(log2(norm1));          % Leading-one bit position
            w1     = w1 + (mu1_hw * 2^(-shift1)) * e1(i) * u1;
        end

        % Update delay lines
        buf_e1 = [e1(i); buf_e1(1:end-1)];
        buf_x  = [e2(i); buf_x(1:end-1)];

        % Stage 2: Log Worst-Case Peaks 
        peak.y1 = max(peak.y1, abs(y1_val));
        peak.y2 = max(peak.y2, abs(y2_val));
        if ~talking
            peak.norm1 = max(peak.norm1, norm1);
            minval.norm1 = min(minval.norm1, norm1);
        end
        if talking
            peak.norm2 = max(peak.norm2, norm2);
            minval.norm2 = min(minval.norm2, norm2);
        end
        peak.P_d  = max(peak.P_d,  P_d);
        peak.P_x  = max(peak.P_x,  P_x);
        peak.P_e1 = max(peak.P_e1, P_e1);

        % Track actual signed minima for signals updated sample by sample
        minval.y1  = min(minval.y1, y1_val);
        minval.y2  = min(minval.y2, y2_val);
        minval.P_d = min(minval.P_d, P_d);
        minval.P_x = min(minval.P_x, P_x);
        minval.P_e1 = min(minval.P_e1, P_e1);
    end

    % Log vector peaks after scenario finishes
    peak.d  = max(peak.d,  max(abs(d)));
    peak.x  = max(peak.x,  max(abs(x)));
    peak.e1 = max(peak.e1, max(abs(e1)));
    peak.e2 = max(peak.e2, max(abs(e2)));
    peak.w1 = max(peak.w1, max(abs(w1)));
    peak.w2 = max(peak.w2, max(abs(w2)));

    % Track actual signed minima after each scenario
    minval.d  = min(minval.d,  min(d));
    minval.x  = min(minval.x,  min(x));
    minval.e1 = min(minval.e1, min(e1));
    minval.e2 = min(minval.e2, min(e2));
    minval.w1 = min(minval.w1, min(w1));
    minval.w2 = min(minval.w2, min(w2));

    % SNR Metrics
    if sc == 8
        s_ref = s8; curr_mask = abs(s8) > 0.02;
    elseif sc == 5
        s_ref = s5; curr_mask = speech_mask;
    else
        s_ref = s;  curr_mask = speech_mask;
    end
    metric_idx = steady_idx(curr_mask(steady_idx));
    desired    = s_ref(metric_idx);

    signal_power       = mean(desired.^2);
    input_noise_power  = mean((d(metric_idx)  - desired).^2);
    output_noise_power = mean((e1(metric_idx) - desired).^2);
    noise_floor        = 1e-12 * signal_power;

    input_snr(sc)   = 10 * log10(signal_power / max(input_noise_power,  noise_floor));
    output_snr(sc)  = 10 * log10(signal_power / max(output_noise_power, noise_floor));
    improvement(sc) = output_snr(sc) - input_snr(sc);
end

% Print Stage 1 SNR Table
results_table = table(case_names, round(input_snr, 2), round(improvement, 2), round(output_snr, 2), ...
    'VariableNames', {'Case_Name', 'Input_SNR_dB', 'Improvement_dB', 'Output_SNR_dB'});
disp('=== STAGE 1: HARDWARE-FRIENDLY FLOATING-POINT RESULTS ===');
disp(results_table);

% Print Stage 2 Dynamic Range & Recommended Integer Bits (IWL)
sig_names = fieldnames(peak);
max_abs_vals = cellfun(@(f) peak.(f), sig_names);
min_vals = cellfun(@(f) minval.(f), sig_names);

% Required signed integer bits, including the sign bit.
% The largest absolute endpoint determines the required magnitude range.
req_iwl = max(1, ceil(log2(max_abs_vals + 1e-12)) + 1);

range_tbl = table(sig_names, min_vals, max_abs_vals, req_iwl, ...
    'VariableNames', {'Signal', 'Minimum_Value', 'Maximum_Absolute_Value', ...
                      'Min_Signed_Int_Bits'});

disp('=== STAGE 2: DYNAMIC RANGE PROFILE (ACROSS ALL 8 SCENARIOS) ===');
disp(range_tbl);
%% Functions
%% get audio and align it 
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

