"""Signal analysis: RMS / peak levels and a Welch-averaged spectrum, all in dB relative to full scale."""
import numpy as np

EPS = 1e-12


def rms(x):
    return float(np.sqrt(np.mean(np.square(x, dtype=np.float64)))) if len(x) else 0.0


def peak(x):
    return float(np.max(np.abs(x))) if len(x) else 0.0


def to_db(v):
    return 20.0 * np.log10(max(float(v), EPS))


def spectrum(x, fs, nfft=2048):
    """Welch-averaged amplitude spectrum in dBFS (a full-scale sine reads 0 dB).

    Returns (freqs_hz, level_db). Signals shorter than ``nfft`` are zero-padded.
    """
    x = np.asarray(x, dtype=np.float64)
    if len(x) < nfft:
        x = np.concatenate([x, np.zeros(nfft - len(x))])
    win = np.hanning(nfft)
    hop = nfft // 2
    starts = range(0, len(x) - nfft + 1, hop)
    acc = np.zeros(nfft // 2 + 1)
    cnt = 0
    for s in starts:
        seg = x[s:s + nfft] * win
        acc += np.abs(np.fft.rfft(seg)) ** 2
        cnt += 1
    amp = np.sqrt(acc / max(cnt, 1)) * 2.0 / np.sum(win)
    f = np.fft.rfftfreq(nfft, 1.0 / fs)
    return f, 20.0 * np.log10(np.maximum(amp, EPS))


def analyze(orig, enh, fs, nfft=2048):
    """Everything the KPI cards show. Returns None when there is not enough data."""
    n = min(len(orig), len(enh))
    if n < 64:
        return None
    o, e = np.asarray(orig[-n:], dtype=np.float64), np.asarray(enh[-n:], dtype=np.float64)
    ro, re_ = rms(o), rms(e)
    f, so = spectrum(o, fs, nfft)
    _, se = spectrum(e, fs, nfft)
    lo = max(2, int(40.0 / (fs / nfft)))                 # ignore DC / rumble below ~40 Hz
    k = lo + int(np.argmax(so[lo:]))
    kk = slice(max(k - 1, 0), k + 2)                      # +-1 bin, tolerant to leakage
    dom_o, dom_e = float(np.max(so[kk])), float(np.max(se[kk]))
    floor_o, floor_e = float(np.median(so[lo:])), float(np.median(se[lo:]))
    # strongest attenuation among spectral components that clearly stand out of the noise floor
    sig = np.flatnonzero(so[lo:] > floor_o + 12.0) + lo
    if len(sig):
        diff = so[sig] - se[sig]
        j = int(np.argmax(diff))
        att_db, att_hz = float(diff[j]), float(f[sig[j]])
    else:
        att_db, att_hz = 0.0, float(f[k])
    return {
        "n": n, "duration": n / fs,
        "rms_o": ro, "rms_e": re_,
        "rms_o_db": to_db(ro), "rms_e_db": to_db(re_),
        "reduction_db": to_db(ro) - to_db(re_),
        "reduction_pct": 100.0 * (1.0 - re_ / ro) if ro > EPS else 0.0,
        "peak_o": peak(o), "peak_e": peak(e),
        "dom_hz": float(f[k]), "dom_o_db": dom_o, "dom_e_db": dom_e, "dom_kept_db": dom_e - dom_o,
        "att_db": att_db, "att_hz": att_hz,
        "floor_o_db": floor_o, "floor_e_db": floor_e, "floor_delta_db": floor_o - floor_e,
        "f": f, "spec_o": so, "spec_e": se,
    }


def envelope(x, i0, i1, max_pts=1800):
    """Min/max decimation of x[i0:i1] for plotting. Returns (sample_index, value) arrays."""
    i0, i1 = max(0, int(i0)), min(len(x), int(i1))
    if i1 - i0 < 2:
        return np.array([]), np.array([])
    seg = x[i0:i1]
    n = len(seg)
    if n <= 2 * max_pts:
        return np.arange(i0, i1, dtype=np.float64), seg
    block = n // max_pts
    m = (n // block) * block
    r = seg[:m].reshape(-1, block)
    mn, mx = r.min(axis=1), r.max(axis=1)
    y = np.empty(2 * len(mn), dtype=np.float32)
    y[0::2], y[1::2] = mn, mx
    centers = i0 + (np.arange(len(mn)) + 0.5) * block
    return np.repeat(centers, 2), y
