clear; clc; close all;

%% 1. System & Fixed-Point Configuration (Locked Spec: K1=20, K2=10)
fs       = 16000;
duration = 10;
N        = fs * duration;      % 160,000 samples (or set N_export < N for fast RTL sim)

K1 = 20;                       % Filter 1 (Noise Canceller) order
K2 = 10;                       % Filter 2 (Crosstalk Canceller) order

FW_SIG  = 13;                  % Audio Q3.13 (16-bit signed)
FW_WTAP = 16;                  % FIR tap Q2.16 (18-bit signed)
FW_WACC = 22;                  % Weight accumulator Q2.22 (24-bit signed)
FW_PWR  = 26;                  % Squared power Q6.26 (32-bit unsigned)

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

rng(42);

%% 2. Generate Scenario 8 Inputs (Realistic Speech + Street Noise + Crosstalk)
room_path = [0.8; -0.4; 0.25; -0.15; 0.1; -0.08; 0.06; -0.04; ...
             0.03; -0.025; 0.02; -0.015; 0.01; -0.008; 0.006; -0.004; 0.002];

lead_samples = round(0.5 * fs);
s8_body      = 0.25 * load_and_prep('speech2.wav', fs, N - lead_samples);
s8           = [zeros(lead_samples, 1); s8_body];

mic_delay    = 3;
s8_delayed   = [zeros(mic_delay, 1); s8(1:end-mic_delay)];
leak_path8   = [0.40; -0.18; 0.09; -0.04];
crosstalk8   = filter(leak_path8, 1, s8_delayed);

street_noise8 = 0.20 * load_and_prep('street2.wav', fs, N);
x_float       = street_noise8 + crosstalk8;
d_float       = s8 + filter(room_path, 1, street_noise8) + 0.01 * randn(N, 1);

% Quantize inputs to 16-bit signed Q3.13 (matches INMP441 [23:8])
x_q = sat(round(x_float * 2^FW_SIG), MIN_SIG, MAX_SIG);
d_q = sat(round(d_float * 2^FW_SIG), MIN_SIG, MAX_SIG);

% Input clipping report (a silent clip would hide inside the golden vectors)
fprintf('Input clipping: x = %d samples, d = %d samples\n', ...
        nnz(abs(x_float * 2^FW_SIG) > MAX_SIG), nnz(abs(d_float * 2^FW_SIG) > MAX_SIG));

%% 3. Run Bit-True Fixed-Point Reference Loop
w1_q       = zeros(K1, 1);
w2_q       = zeros(K2, 1);
buf_x      = zeros(K1, 1);
buf_e1     = zeros(K2, 1);

e1_q       = zeros(N, 1);
e2_q       = zeros(N, 1);
vad_q      = zeros(N, 1);

P_d        = 2^(FW_PWR - 12);
P_x        = 2^(FW_PWR - 12);
P_e1       = 2^(FW_PWR - 12);
P_d_bg     = 2^(FW_PWR - 12);
P_x_bg     = 2^(FW_PWR - 12);
P_e1_floor = 2^(FW_PWR - 10);

vad_hangover = 0;
talking      = false;
warmup_vad   = 256;

for i = 1:N
    u2     = buf_e1(:);
    u1_pre = [x_q(i); buf_x(1:end-1)];

    % Pre-VAD FIR1 evaluation (taps saturated to 18-bit signed Q2.16)
    w1_tap  = sat(rshift(w1_q, FW_WACC - FW_WTAP), MIN_WTAP, MAX_WTAP);
    y1_pre  = sat(rshift(w1_tap' * u1_pre, FW_WTAP), MIN_SIG, MAX_SIG);
    e1_curr = sat(d_q(i) - y1_pre, MIN_SIG, MAX_SIG);

    % Fast power EMAs (beta = 2^-6)
    P_d  = P_d  + floor((d_q(i)^2  - P_d)  / 64);
    P_x  = P_x  + floor((x_q(i)^2  - P_x)  / 64);
    P_e1 = P_e1 + floor((e1_curr^2 - P_e1) / 64);

    % Slow background floors during silence (beta = 2^-8)
    if ~talking
        P_e1_floor = max(P_e1_floor + floor((P_e1 - P_e1_floor) / 256), FLOOR_MIN);
        P_x_bg     = max(P_x_bg     + floor((P_x  - P_x_bg)     / 256), FLOOR_MIN);
        P_d_bg     = max(P_d_bg     + floor((P_d  - P_d_bg)     / 256), FLOOR_MIN);
    end

    % Division-free VAD cross-multiplication (integer-exact: uint64 products,
    % fractional thresholds scaled to integer ratios -> shift-add in RTL)
    lhs_ratio = uint64(P_d) * uint64(P_x_bg);
    rhs_ratio = uint64(P_x) * uint64(P_d_bg);
    e1_hi     = (2 * P_e1 > 5 * P_e1_floor);                       % P_e1 > 2.5 * floor
    if P_x > 2 * P_x_bg
        speech_detected = (i > warmup_vad) && e1_hi && (4 * lhs_ratio > 9 * rhs_ratio);        % ratio > 2.25
    else
        speech_detected = (i > warmup_vad) && e1_hi && ...
                          ((8 * lhs_ratio > 11 * rhs_ratio) || (P_e1 > 4 * P_e1_floor));       % ratio > 1.375
    end

    if speech_detected
        vad_hangover = 256;
    elseif vad_hangover > 0
        vad_hangover = vad_hangover - 1;
    end
    talking  = (vad_hangover > 0);
    vad_q(i) = double(talking);

    % Dual-filter NLMS update
    if talking
        w2_tap  = sat(rshift(w2_q, FW_WACC - FW_WTAP), MIN_WTAP, MAX_WTAP);
        y2_val  = sat(rshift(w2_tap' * u2, FW_WTAP), MIN_SIG, MAX_SIG);
        e2_q(i) = sat(x_q(i) - y2_val, MIN_SIG, MAX_SIG);

        u1      = [e2_q(i); buf_x(1:end-1)];
        y1_val  = sat(rshift(w1_tap' * u1, FW_WTAP), MIN_SIG, MAX_SIG);
        e1_q(i) = sat(d_q(i) - y1_val, MIN_SIG, MAX_SIG);

        norm2_int = min(EPS2_INT + (u2' * u2), MAX_PWR);
        shift2    = ceil(log2(norm2_int)) - FW_PWR;
        tot_sh2   = (2*FW_SIG - FW_WACC) + MU2_SHIFT + shift2;   % always >= 10 (norm >= EPS2_INT)
        dw2       = rshift(e2_q(i) * u2, tot_sh2);
        w2_q      = sat(w2_q + dw2, MIN_WACC, MAX_WACC);
    else
        e2_q(i) = x_q(i);
        u1      = [e2_q(i); buf_x(1:end-1)];
        y1_val  = sat(rshift(w1_tap' * u1, FW_WTAP), MIN_SIG, MAX_SIG);
        e1_q(i) = sat(d_q(i) - y1_val, MIN_SIG, MAX_SIG);

        norm1_int = min(EPS1_INT + (u1' * u1), MAX_PWR);
        shift1    = ceil(log2(norm1_int)) - FW_PWR;
        tot_sh1   = (2*FW_SIG - FW_WACC) + MU1_SHIFT + shift1;   % always >= 7 (norm >= EPS1_INT)
        dw1       = rshift(e1_q(i) * u1, tot_sh1);
        w1_q      = sat(w1_q + dw1, MIN_WACC, MAX_WACC);
    end

    buf_e1 = [e1_q(i); buf_e1(1:end-1)];
    buf_x  = [e2_q(i); buf_x(1:end-1)];
end

%% 4. Export Two's-Complement .hex Files for Verilog $readmemh
out_dir = 'golden_vectors_sc8';
if ~exist(out_dir, 'dir'), mkdir(out_dir); end

% Export full 160,000 samples (or change to e.g. 32000 for 2-second quick sim)
N_export = N;

write_hex16(fullfile(out_dir, 'd_in.hex'),      d_q(1:N_export));
write_hex16(fullfile(out_dir, 'x_in.hex'),      x_q(1:N_export));
write_hex16(fullfile(out_dir, 'e1_golden.hex'), e1_q(1:N_export));
write_hex16(fullfile(out_dir, 'e2_golden.hex'), e2_q(1:N_export));
write_hex1 (fullfile(out_dir, 'vad_golden.hex'), vad_q(1:N_export));

fprintf('Exported %d golden samples to folder: %s/\n', N_export, out_dir);
fprintf('  - d_in.hex       (16-bit 2''s complement hex)\n');
fprintf('  - x_in.hex       (16-bit 2''s complement hex)\n');
fprintf('  - e1_golden.hex  (16-bit 2''s complement hex)\n');
fprintf('  - e2_golden.hex  (16-bit 2''s complement hex)\n');
fprintf('  - vad_golden.hex (1-bit flag hex: 0 or 1)\n');

%% Helper Functions
function write_hex16(filepath, vec_int16)
    % Convert signed [-32768, 32767] to 16-bit unsigned 2's complement representation
    u16 = mod(round(vec_int16), 65536);
    fid = fopen(filepath, 'w');
    fprintf(fid, '%04X\n', u16);
    fclose(fid);
end

function write_hex1(filepath, vec_bit)
    fid = fopen(filepath, 'w');
    fprintf(fid, '%01X\n', round(vec_bit ~= 0));
    fclose(fid);
end

function y = load_and_prep(filename, fs_target, N_target)
    [raw, fs_orig] = audioread(filename);
    if size(raw, 2) > 1, raw = mean(raw, 2); end
    if fs_orig ~= fs_target, raw = resample(raw, fs_target, fs_orig); end
    if length(raw) < N_target, raw = repmat(raw, ceil(N_target / length(raw)), 1); end
    y = raw(1:N_target);
    y = y / (rms(y) + 1e-9);
end
