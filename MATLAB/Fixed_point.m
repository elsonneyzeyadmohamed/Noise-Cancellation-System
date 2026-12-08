clear; clc; close all;

% 1. System & Simulation Parameters
fs = 16000;
duration = 10;
N = fs * duration;
n = (0:N-1)';

K1 = 20;                     % Filter 1 (Noise Canceller) order (covers 17-tap room_path)
K2 = 10;                     % Filter 2 (Crosstalk Canceller) order

% Hardware-Friendly Power-of-2 Step Sizes & Regularization
mu1_hw   = 2^-7;             % 0.0078125 (right shift by 7)
mu2_hw   = 2^-8;             % 0.00390625 (right shift by 8)
eps_reg1 = 2^-4;             % 0.0625
eps_reg2 = 2^-2;             % 0.25

rng(42);

% 2. Generate Bursty Clean Speech s[n]
env = 0.7 + 0.3 * sin(2 * pi * 7 * n / fs) + 0.15 * sin(2 * pi * 13 * n / fs);
cycle_pos = mod(n / fs, 0.20);
speech_mask = (cycle_pos >= 0.04) & (cycle_pos <= 0.14);
env = env .* speech_mask;

s = 0.5 * env .* (sin(2*pi*220*n/fs) + 0.6*sin(2*pi*440*n/fs) + ...
                  0.35*sin(2*pi*660*n/fs) + 0.15*sin(2*pi*880*n/fs));
s_delayed = [0; s(1:end-1)];

% Passive decaying room & leak paths (loop gain < 1)
room_path = [0.8; -0.4; 0.25; -0.15; 0.1; -0.08; 0.06; -0.04; ...
             0.03; -0.025; 0.02; -0.015; 0.01; -0.008; 0.006; -0.004; 0.002];
leak_path = [0.25; -0.12; 0.06; -0.03; 0.015; -0.008; 0.004; -0.002];

% 3. Generate the 8 Noise/Interference Scenarios
scenarios = {
    '1. Broadband White Noise', ...
    '2. Narrowband Hum (1 kHz)', ...
    '3. Other Person Talking', ...
    '4. Uncorrelated Mic Noise', ...
    '5. Speech Crosstalk (Leak)', ...
    '6. Combined Realistic Mix', ...
    '7. Moving person in different Places', ...
    '8. Realistic simulation'
};

X_all = zeros(N, 8);
D_all = zeros(N, 8);

% Scenario 1: Broadband White Noise
noise_bb = 0.4 * randn(N, 1);
X_all(:,1) = noise_bb;
D_all(:,1) = s + filter(room_path, 1, noise_bb);

% Scenario 2: Narrowband Hum (1 kHz)
noise_nb = 0.5 * sin(2 * pi * 1000 * n / fs);
X_all(:,2) = noise_nb;
D_all(:,2) = s + filter(room_path, 1, noise_nb);

% Scenario 3: Other Person Talking
other_voice = 0.5 * (sin(2*pi*250*n/fs) + 0.5*sin(2*pi*750*n/fs)) .* abs(sin(2*pi*3.5*n/fs));
X_all(:,3) = other_voice;
D_all(:,3) = s + filter(room_path, 1, other_voice);

% Scenario 4: Uncorrelated Mic Noise
X_all(:,4) = 0.05 * randn(N, 1);
D_all(:,4) = s + 0.35 * randn(N, 1);

% Scenario 5: Speech Crosstalk
consonants = 0.08 * env .* filter([1 -0.85], 1, randn(N, 1));
s5 = s + consonants;
s_delayed5 = [0; s5(1:end-1)];
X_all(:,5) = noise_bb + filter(leak_path, 1, s_delayed5);
D_all(:,5) = s5 + filter(room_path, 1, noise_bb);

% Scenario 6: Combined Realistic Mix
ext_mix = 0.3 * noise_bb + 0.25 * noise_nb + 0.35 * other_voice;
X_all(:,6) = ext_mix + filter(leak_path, 1, s_delayed);
D_all(:,6) = s + filter(room_path, 1, ext_mix) + 0.05 * randn(N, 1);

% Scenario 7: Time-Varying Channel
room_path_1 = [0.8; -0.4; 0.25; -0.15; 0.1; -0.08; 0.06; -0.04];
leak_path_1 = [0.25; -0.12; 0.05];
room_path_2 = [0.55; 0.35; -0.30; 0.20; -0.12; 0.09; -0.05; 0.03];
leak_path_2 = [0.35; 0.10; -0.08];
half = round(N/2);
noise_dyn = [0.3 * noise_bb(1:half); 0.5 * noise_bb(half+1:end) + 0.2 * noise_nb(half+1:end)];
X_all(:,7) = noise_dyn + [filter(leak_path_1, 1, s_delayed(1:half)); filter(leak_path_2, 1, s_delayed(half+1:end))];
D_all(:,7) = s + [filter(room_path_1, 1, noise_dyn(1:half)); filter(room_path_2, 1, noise_dyn(half+1:end))];

% Scenario 8: Realistic Speech + Street Noise + Crosstalk
lead_samples = round(0.5 * fs);
s8_body = 0.25 * load_and_prep('speech2.wav', fs, N - lead_samples);
s8 = [zeros(lead_samples, 1); s8_body];

mic_delay = 3;
s8_delayed = [zeros(mic_delay, 1); s8(1:end-mic_delay)];
leak_path8 = [0.40; -0.18; 0.09; -0.04];
crosstalk8 = filter(leak_path8, 1, s8_delayed);

street_noise8 = 0.20 * load_and_prep('street2.wav', fs, N);
X_all(:,8) = street_noise8 + crosstalk8;
rng(42);   % re-seed so the scenario-8 dither is identical to gen_golden_vectors_sc8.m
D_all(:,8) = s8 + filter(room_path, 1, street_noise8) + 0.01 * randn(N, 1);

warmup_samples = round(0.5 * fs);
steady_idx = warmup_samples:N;
case_names = scenarios';

%% ========================================================================
%  PART A: STAGE 1 HARDWARE-FRIENDLY FLOATING-POINT REFERENCE
%  ========================================================================
input_snr_flt   = zeros(8, 1);
imp_flt         = zeros(8, 1);
output_snr_flt  = zeros(8, 1);
vad_flt_all     = zeros(N, 8);      % VAD flags, for float-vs-fixed comparison

for sc = 1:8
    x = X_all(:, sc);
    d = D_all(:, sc);

    w1 = zeros(K1, 1); w2 = zeros(K2, 1);
    buf_x = zeros(K1, 1); buf_e1 = zeros(K2, 1);
    e1 = zeros(N, 1); e2 = zeros(N, 1);

    P_d = 2^-12; P_x = 2^-12; P_e1 = 2^-12;
    P_d_bg = 2^-12; P_x_bg = 2^-12; P_e1_floor = 2^-10;
    vad_hangover = 0; talking = false; warmup_vad = 256;

    for i = 1:N
        u2 = buf_e1(:);
        u1_pre = [x(i); buf_x(1:end-1)];
        e1_curr = d(i) - (w1' * u1_pre);

        P_d  = P_d  + (d(i)^2    - P_d)  * 2^-6;
        P_x  = P_x  + (x(i)^2    - P_x)  * 2^-6;
        P_e1 = P_e1 + (e1_curr^2 - P_e1) * 2^-6;

        if ~talking
            P_e1_floor = max(P_e1_floor + (P_e1 - P_e1_floor) * 2^-8, 2^-14);
            P_x_bg     = max(P_x_bg     + (P_x  - P_x_bg)     * 2^-8, 2^-14);
            P_d_bg     = max(P_d_bg     + (P_d  - P_d_bg)     * 2^-8, 2^-14);
        end

        lhs_ratio = P_d * P_x_bg;
        rhs_ratio = P_x * P_d_bg;
        if P_x > 2.0 * P_x_bg
            speech_detected = (i > warmup_vad) && (P_e1 > 2.5 * P_e1_floor) && (lhs_ratio > 2.25 * rhs_ratio);
        else
            speech_detected = (i > warmup_vad) && (P_e1 > 2.5 * P_e1_floor) && ...
                              ((lhs_ratio > 1.375 * rhs_ratio) || (P_e1 > 4.0 * P_e1_floor));
        end

        if speech_detected, vad_hangover = 256;
        elseif vad_hangover > 0, vad_hangover = vad_hangover - 1;
        end
        talking = (vad_hangover > 0);
        vad_flt_all(i, sc) = double(talking);

        if talking
            e2(i)  = x(i) - (w2' * u2);
            u1     = [e2(i); buf_x(1:end-1)];
            e1(i)  = d(i) - (w1' * u1);
            shift2 = ceil(log2(eps_reg2 + (u2' * u2)));
            w2     = w2 + (mu2_hw * 2^(-shift2)) * e2(i) * u2;
        else
            e2(i)  = x(i);
            u1     = [e2(i); buf_x(1:end-1)];
            e1(i)  = d(i) - (w1' * u1);
            shift1 = ceil(log2(eps_reg1 + (u1' * u1)));
            w1     = w1 + (mu1_hw * 2^(-shift1)) * e1(i) * u1;
        end

        buf_e1 = [e1(i); buf_e1(1:end-1)];
        buf_x  = [e2(i); buf_x(1:end-1)];
    end

    if sc == 8, s_ref = s8; curr_mask = abs(s8) > 0.02;
    elseif sc == 5, s_ref = s5; curr_mask = speech_mask;
    else, s_ref = s; curr_mask = speech_mask;
    end
    metric_idx = steady_idx(curr_mask(steady_idx));
    desired = s_ref(metric_idx);

    sig_p   = mean(desired.^2);
    in_n_p  = mean((d(metric_idx)  - desired).^2);
    out_n_p = mean((e1(metric_idx) - desired).^2);
    flr_p   = 1e-12 * sig_p;

    input_snr_flt(sc)  = 10 * log10(sig_p / max(in_n_p,  flr_p));
    output_snr_flt(sc) = 10 * log10(sig_p / max(out_n_p, flr_p));
    imp_flt(sc)        = output_snr_flt(sc) - input_snr_flt(sc);
end

%% ========================================================================
%  PART B: STAGE 3/4 BIT-TRUE 16-BIT (Q3.13) FIXED-POINT MODEL
%  ========================================================================
FW_SIG  = 13;   % Audio Q3.13 (16-bit signed)
FW_WTAP = 16;   % FIR tap Q2.16 (18-bit signed)
FW_WACC = 22;   % Weight accumulator Q2.22 (24-bit signed)
FW_PWR  = 26;   % Squared power Q6.26 (32-bit unsigned)

MAX_SIG  =  2^15 - 1;   MIN_SIG  = -2^15;
MAX_WTAP =  2^17 - 1;   MIN_WTAP = -2^17;     % 18-bit signed tap range
MAX_WACC =  2^23 - 1;   MIN_WACC = -2^23;
MAX_PWR  =  2^32 - 1;                         % 32-bit unsigned power range

MU1_SHIFT = 7;
MU2_SHIFT = 8;
EPS1_INT  = 2^(FW_PWR - 4);
EPS2_INT  = 2^(FW_PWR - 2);
FLOOR_MIN = 2^(FW_PWR - 14);

rshift = @(val, sh) floor((val + 2^(sh - 1)) / 2^sh);
sat    = @(val, lo, hi) min(max(val, lo), hi);

imp_fxp     = zeros(8, 1);
out_snr_fxp = zeros(8, 1);
vad_mismatch = zeros(8, 1);     % % of samples where float and fixed VAD disagree

for sc = 1:8
    x_q = sat(round(X_all(:, sc) * 2^FW_SIG), MIN_SIG, MAX_SIG);
    d_q = sat(round(D_all(:, sc) * 2^FW_SIG), MIN_SIG, MAX_SIG);

    w1_q   = zeros(K1, 1);
    w2_q   = zeros(K2, 1);
    buf_x  = zeros(K1, 1);
    buf_e1 = zeros(K2, 1);

    e1_q = zeros(N, 1);
    e2_q = zeros(N, 1);
    vad_q = zeros(N, 1);

    P_d = 2^(FW_PWR - 12); P_x = 2^(FW_PWR - 12); P_e1 = 2^(FW_PWR - 12);
    P_d_bg = 2^(FW_PWR - 12); P_x_bg = 2^(FW_PWR - 12); P_e1_floor = 2^(FW_PWR - 10);
    vad_hangover = 0; talking = false; warmup_vad = 256;

    for i = 1:N
        u2     = buf_e1(:);
        u1_pre = [x_q(i); buf_x(1:end-1)];

        w1_tap  = sat(rshift(w1_q, FW_WACC - FW_WTAP), MIN_WTAP, MAX_WTAP);
        y1_pre  = sat(rshift(w1_tap' * u1_pre, FW_WTAP), MIN_SIG, MAX_SIG);
        e1_curr = sat(d_q(i) - y1_pre, MIN_SIG, MAX_SIG);

        P_d  = P_d  + floor((d_q(i)^2  - P_d)  / 64);
        P_x  = P_x  + floor((x_q(i)^2  - P_x)  / 64);
        P_e1 = P_e1 + floor((e1_curr^2 - P_e1) / 64);

        if ~talking
            P_e1_floor = max(P_e1_floor + floor((P_e1 - P_e1_floor) / 256), FLOOR_MIN);
            P_x_bg     = max(P_x_bg     + floor((P_x  - P_x_bg)     / 256), FLOOR_MIN);
            P_d_bg     = max(P_d_bg     + floor((P_d  - P_d_bg)     / 256), FLOOR_MIN);
        end

        % Integer-exact VAD: uint64 products, fractional thresholds as integer ratios
        lhs_ratio = uint64(P_d) * uint64(P_x_bg);
        rhs_ratio = uint64(P_x) * uint64(P_d_bg);
        e1_hi     = (2 * P_e1 > 5 * P_e1_floor);                   % P_e1 > 2.5 * floor
        if P_x > 2 * P_x_bg
            speech_detected = (i > warmup_vad) && e1_hi && (4 * lhs_ratio > 9 * rhs_ratio);    % ratio > 2.25
        else
            speech_detected = (i > warmup_vad) && e1_hi && ...
                              ((8 * lhs_ratio > 11 * rhs_ratio) || (P_e1 > 4 * P_e1_floor));   % ratio > 1.375
        end

        if speech_detected, vad_hangover = 256;
        elseif vad_hangover > 0, vad_hangover = vad_hangover - 1;
        end
        talking = (vad_hangover > 0);
        vad_q(i) = double(talking);

        if talking
            w2_tap  = sat(rshift(w2_q, FW_WACC - FW_WTAP), MIN_WTAP, MAX_WTAP);
            y2_val  = sat(rshift(w2_tap' * u2, FW_WTAP), MIN_SIG, MAX_SIG);
            e2_q(i) = sat(x_q(i) - y2_val, MIN_SIG, MAX_SIG);

            u1      = [e2_q(i); buf_x(1:end-1)];
            y1_val  = sat(rshift(w1_tap' * u1, FW_WTAP), MIN_SIG, MAX_SIG);
            e1_q(i) = sat(d_q(i) - y1_val, MIN_SIG, MAX_SIG);

            norm2_int = min(EPS2_INT + (u2' * u2), MAX_PWR);
            shift2    = ceil(log2(norm2_int)) - FW_PWR;
            tot_sh2   = (2*FW_SIG - FW_WACC) + MU2_SHIFT + shift2;   % always >= 10
            dw2       = rshift(e2_q(i) * u2, tot_sh2);
            w2_q      = sat(w2_q + dw2, MIN_WACC, MAX_WACC);
        else
            e2_q(i) = x_q(i);
            u1      = [e2_q(i); buf_x(1:end-1)];
            y1_val  = sat(rshift(w1_tap' * u1, FW_WTAP), MIN_SIG, MAX_SIG);
            e1_q(i) = sat(d_q(i) - y1_val, MIN_SIG, MAX_SIG);

            norm1_int = min(EPS1_INT + (u1' * u1), MAX_PWR);
            shift1    = ceil(log2(norm1_int)) - FW_PWR;
            tot_sh1   = (2*FW_SIG - FW_WACC) + MU1_SHIFT + shift1;   % always >= 7
            dw1       = rshift(e1_q(i) * u1, tot_sh1);
            w1_q      = sat(w1_q + dw1, MIN_WACC, MAX_WACC);
        end

        buf_e1 = [e1_q(i); buf_e1(1:end-1)];
        buf_x  = [e2_q(i); buf_x(1:end-1)];
    end

    vad_mismatch(sc) = 100 * mean(vad_flt_all(:, sc) ~= vad_q);

    e1_float = e1_q / 2^FW_SIG;
    d_float  = d_q  / 2^FW_SIG;

    if sc == 8, s_ref = s8; curr_mask = abs(s8) > 0.02;
    elseif sc == 5, s_ref = s5; curr_mask = speech_mask;
    else, s_ref = s; curr_mask = speech_mask;
    end
    metric_idx = steady_idx(curr_mask(steady_idx));
    desired    = s_ref(metric_idx);

    sig_p   = mean(desired.^2);
    in_n_p  = mean((d_float(metric_idx)  - desired).^2);
    out_n_p = mean((e1_float(metric_idx) - desired).^2);
    flr_p   = 1e-12 * sig_p;

    in_snr_val      = 10 * log10(sig_p / max(in_n_p,  flr_p));
    out_snr_fxp(sc) = 10 * log10(sig_p / max(out_n_p, flr_p));
    imp_fxp(sc)     = out_snr_fxp(sc) - in_snr_val;
end

%% ========================================================================
%  COMPARISON TABLE
%  ========================================================================
fxp_table = table(case_names, round(input_snr_flt, 2), round(imp_flt, 2), round(imp_fxp, 2), ...
                  round(imp_fxp - imp_flt, 2), round(out_snr_fxp, 2), round(vad_mismatch, 2), ...
    'VariableNames', {'Case_Name', 'Input_SNR_dB', 'Float_Imp_dB', 'Fixed16_Imp_dB', 'Delta_dB', 'Fixed16_Out_SNR_dB', 'VAD_Mismatch_pct'});

disp('=== 16-BIT (Q3.13) BIT-TRUE FIXED-POINT vs. FLOATING-POINT ===');
disp(fxp_table);

%% Helper Function
function y = load_and_prep(filename, fs_target, N_target)
    [raw, fs_orig] = audioread(filename);
    if size(raw, 2) > 1, raw = mean(raw, 2); end
    if fs_orig ~= fs_target, raw = resample(raw, fs_target, fs_orig); end
    if length(raw) < N_target, raw = repmat(raw, ceil(N_target / length(raw)), 1); end
    y = raw(1:N_target);
    y = y / (rms(y) + 1e-9);
end
