# ANC Audio Dashboard

Windows desktop GUI for original microphone (`d_q`) and enhanced ANC (`e1_out`) signals. It includes three side-by-side panels, local WAV pair loading, Demo Mode, playback, analysis, and export.

## Install and launch

Install Python 3.10+ with Tk support. From this folder in PowerShell:

```powershell
python -m venv .venv
.venv\Scripts\python.exe -m pip install -r requirements.txt
.venv\Scripts\python.exe main.py
```

No environment activation is needed. Install packages once; use the last command for later launches.

## Use

- **Demo Mode:** connect, then Start for continuous simulated audio. Stop pauses the source and retains samples. Enter 0.1–60 seconds and click Capture for a fresh fixed-duration recording.
- **Load WAV Pair:** select original/before WAV, then enhanced/after WAV. Both files need matching sample rates. PCM 8/16/24/32-bit are supported; stereo is downmixed to mono and the longer recording is trimmed to the shorter length.
- **Visualization:** three side-by-side panels show original waveform, enhanced waveform, and spectrum. Use plot toolbar zoom/pan. KPI cards show RMS and reduction.
- **Playback:** each signal panel has Play and Stop. The shared seek bar moves through the current playback. Requires sounddevice and an audio output device.
- **Save WAV Pair:** choose an output folder for two mono 16-bit PCM WAV files; sample rate is preserved.

## RTL limitation

The current RTL UART bridge carries AXI control and telemetry, not audio samples. `sources.py` contains a parser for the proposed AA-framed stream, but matching RTL transmitter logic is not present, so hardware audio visualization is not ready. Local WAV loading and Demo Mode work independently of FPGA.

The package includes the ZIP companion modules: `analysis.py`, `playback.py`, `sources.py`, `store.py`, `theme.py`, and `widgets.py`, plus `test_core.py`.

## Sample WAV pair

The package includes anc_demo_original.wav and anc_demo_enhanced.wav, a matching 5-second mono 16 kHz PCM pair for trying Load WAV Pair.

