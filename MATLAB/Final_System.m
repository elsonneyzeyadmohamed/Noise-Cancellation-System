clear; clc; close all;

% Dock all figures into a single tabbed window
set(0, 'DefaultFigureWindowStyle', 'docked');

% 1. System & Simulation Parameters
fs = 16000;
duration = 10;             % 0.5s allows multiple speech/silence cycles for convergence
N = fs * duration;
n = (0:N-1)';

K1 = 20;                     % Filter 1 (Noise Canceller) order
K2 = 10;                     % Filter 2 (Crosstalk Canceller) order
mu1_nlms = 0.0065;                 % Filter 1 step-size
mu2_nlms = 0.005;                 % Filter 2 step-size
eps_reg  = 0.25;            % Regularization to prevent division by zero
% Keep the two regularization values separate for later tuning
eps_reg1 = 0.05;
eps_reg2 = eps_reg;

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

X_all(:, 8) = ext_noise8 + crosstalk8;
D_all(:, 8) = s8_with_echo + filter(room_path, 1, ext_noise8) + 0.01 * randn(N, 1);

%scenario 9 direct recording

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

for sc = 1:8
    x = X_all(:, sc);
    d = D_all(:, sc);

    % Initialize adaptive-filter states
    w1 = zeros(K1, 1);
    w2 = zeros(K2, 1);

    % buffers to store in 

    buf_x  = zeros(K1, 1);
    buf_e1 = zeros(K2, 1);

    e1 = zeros(N, 1);
    e2 = zeros(N, 1);
    y1 = zeros(N, 1);


    speech_hangover = 0;   % Counts how many samples since speech ended

    %===================== VAD===========================
    P_d  = 1e-4;          % Smoothed primary mic energy
    P_x  = 1e-4;          % Smoothed reference mic energy
    P_e1 = 1e-4;          % Smoothed residual error energy

    R_bg       = 1.0;     % Adaptive background ratio (P_d / P_x during silence)
    P_e1_floor = 1e-3;    % Adaptive residual noise floor during silence
    P_x_bg     = 1e-4;    
    vad_hangover = 0;     % Hangover counter to avoid moving to silence wrongly
    talking      = false;
    warmup_vad   = 256;   % First ~19 ms: force silence so w1 learns initial room path


    for i = 1:N
        % 1. Compute current filter outputs BEFORE updating weights
        u2 = buf_e1(:);
        u1 = [x(i); buf_x(1:end-1)];
        e1_curr = d(i) - (w1' * u1);

        % 2. Update fast Exponential Moving Average (EMA) powers (~5 ms time constant)
        P_d  = 0.985 * P_d  + 0.015 * (d(i)^2);
        P_x  = 0.985 * P_x  + 0.015 * (x(i)^2);
        P_e1 = 0.985 * P_e1 + 0.015 * (e1_curr^2);

        % 3. Blind Speech Decision (Ratio jump OR Residual jump above noise floor)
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
            vad_hangover = 256;   % Hold talking=1 for ~22 ms to bridge quiet consonants & tails
        elseif vad_hangover > 0
            vad_hangover = vad_hangover - 1;
        end
        talking = (vad_hangover > 0);

        % Dual-Filter Adaptation guided by VAD
        if talking
            % TALKING: Freeze w1, update w2 (LMS) 
            e2(i) = x(i) - (w2' * u2);
            u1    = [e2(i); buf_x(1:end-1)];
            e1(i) = d(i) - (w1' * u1);
            norm2 = eps_reg2 + u2' * u2;
            w2    = w2 + (mu2_nlms/norm2) * e2(i) * u2;
        else
            %  SILENCE: Bypass w2, update w1 (NLMS) & track background floors 
            e2(i) = x(i);
            u1 = [e2(i); buf_x(1:end-1)];
            e1(i) = d(i) - (w1' * u1);

            norm1 = eps_reg1 + u1' * u1;
            w1 = w1 + (mu1_nlms / norm1) * e1(i) * u1;

            % Slowly track changing room/noise floors during confirmed silence
            R_bg = 0.995 * R_bg + 0.005 * ratio_dx;
           
        end

        % Update delay lines
        buf_e1 = [e1(i); buf_e1(1:end-1)];
        buf_x = [e2(i); buf_x(1:end-1)];
    end

    % ================================================================
    % SNR metrics: same speech-active samples, after warmup
    % ================================================================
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
    desired = s_ref(metric_idx);

    input_noise = d(metric_idx) - desired;
    output_noise = e1(metric_idx) - desired;

    signal_power = mean(desired.^2);
    input_noise_power = mean(input_noise.^2);
    output_noise_power = mean(output_noise.^2);

    % Numerical floor: prevents an almost-zero residual from producing
    % meaningless hundreds-of-dB SNR values in this ideal simulation.
    noise_floor = 1e-12 * signal_power;

    input_snr(sc) = 10 * log10(signal_power / ...
        max(input_noise_power, noise_floor));

    output_snr(sc) = 10 * log10(signal_power / ...
        max(output_noise_power, noise_floor));

    improvement(sc) = output_snr(sc) - input_snr(sc);

    % Save Scenario 8 audio for listening
    if sc == 8
        audiowrite('sc8_noisy_input2.wav',    d  / (max(abs(d))  + 1e-9), fs);
        audiowrite('sc8_cleaned_output2.wav', e1 / (max(abs(e1)) + 1e-9), fs);
    end

    % Print residual powers so you can identify near-perfect cancellation
    fprintf('\n%s\n', scenarios{sc});
    fprintf('Input noise power  = %.6e\n', input_noise_power);
    fprintf('Output noise power = %.6e\n', output_noise_power);

    disp('Learned Filter 1 weights (w1):');
    disp(w1');

    disp('Learned Filter 2 weights (w2):');
    disp(w2');

    % Open each scenario as a named tab inside the Figures window
    figure('Name', scenarios{sc}, 'NumberTitle', 'off');
    
    subplot(3, 1, 1);
    plot(t_sec, d, 'r', 'LineWidth', 0.9); hold on;
    plot(t_sec, s_ref, 'g', 'LineWidth', 1.2);
    title(sprintf('%s — Primary Mic Input (Input SNR: %.2f dB)', scenarios{sc}, input_snr(sc)));
    ylabel('Amplitude'); ylim([-1.2 1.2]);
    legend('Noisy Input d[n]', 'Clean Speech s[n]', 'Location', 'northeast');
    grid on;
    
    subplot(3, 1, 2);
    plot(t_sec, e1, 'b', 'LineWidth', 1.1); hold on;
    plot(t_sec, s_ref, 'g--', 'LineWidth', 1.2);
    title(sprintf('Dual-Filter ANC Output (Output SNR: %.2f dB | Improvement: %+.2f dB)', output_snr(sc), improvement(sc)));
    ylabel('Amplitude'); ylim([-1.2 1.2]);
    legend('Cleaned Output e1[n]', 'Clean Speech s[n]', 'Location', 'northeast');
    grid on;
    
    subplot(3, 1, 3);
    plot(t_sec, s_ref - e1, 'k', 'LineWidth', 1.0);
    title('Residual Error (s[n] - e1[n])');
    xlabel('Time (s)'); ylabel('Amplitude'); ylim([-1.2 1.2]);
    grid on;

    % saving for freq domain analysis
    if sc == 3
        d_sc3  = d;
        e1_sc3 = e1;
    elseif sc == 8
        d_sc8  = d;
        e1_sc8 = e1;
        x_sc8 = x;
    end
end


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

