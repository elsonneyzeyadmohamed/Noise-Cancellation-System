"""Audio playback with pause / seek / live A-B switching, built on sounddevice (optional dependency)."""
import threading

import numpy as np


class Player:
    """Plays a snapshot of the recorded signal. ``get_data(which)`` must return a float32 array."""

    OUT_RATES = (None, 48000, 44100)            # None = the recording's own sample rate

    def __init__(self, get_data, get_rate, sd_module=None):
        self.get_data, self.get_rate = get_data, get_rate
        self._sd = sd_module
        self.error = None
        self.state = "stopped"                  # stopped | playing | paused
        self.which = "enhanced"
        self.gain = 1.0
        self._lock = threading.Lock()
        self._stream = None
        self._buf = None                        # snapshot at the stream's rate
        self._buf_rate = 1
        self._pos = 0
        self._rec_rate = 1.0
        self._ended = False

    # -------------------------------------------------------------- availability
    def _sounddevice(self):
        if self._sd is None:
            try:
                import sounddevice as sd
                self._sd = sd
            except Exception as exc:            # not installed or PortAudio missing
                self.error = str(exc)
                return None
        return self._sd

    @property
    def available(self):
        return self._sounddevice() is not None

    # -------------------------------------------------------------- transport
    def play(self, which, start_sec=0.0):
        sd = self._sounddevice()
        if sd is None:
            raise RuntimeError("sounddevice is not available: %s" % self.error)
        data = np.asarray(self.get_data(which), dtype=np.float32).copy()
        if len(data) == 0:
            raise RuntimeError("There is no recording to play.")
        self.stop()
        self._rec_rate = float(self.get_rate())
        last = None
        for out in self.OUT_RATES:
            rate = int(round(self._rec_rate)) if out is None else out
            buf = data if out is None else self._resample(data, self._rec_rate, rate)
            with self._lock:
                self._buf, self._buf_rate, self._ended = buf, rate, False
                self._pos = min(int(start_sec * rate), max(len(buf) - 1, 0))
            try:
                self._stream = sd.OutputStream(samplerate=rate, channels=1, dtype="float32",
                                               callback=self._callback)
                self._stream.start()
                self.which, self.state = which, "playing"
                return
            except Exception as exc:
                last = exc
                self._stream = None
        raise RuntimeError("Could not open an audio output stream: %s" % last)

    def toggle_pause(self):
        if self.state == "playing":
            self.state = "paused"
        elif self.state == "paused":
            self.state = "playing"

    def stop(self):
        stream, self._stream = self._stream, None
        self.state = "stopped"
        if stream is not None:
            try:
                stream.stop()
                stream.close()
            except Exception:
                pass
        with self._lock:
            self._pos = 0

    def seek(self, frac):
        with self._lock:
            if self._buf is not None:
                self._pos = int(np.clip(frac, 0.0, 1.0) * max(len(self._buf) - 1, 0))
                self._ended = False

    def switch(self, which):
        """Change the channel being heard (A/B) without losing the playback position."""
        if which == self.which:
            return
        if self.state == "stopped":
            self.which = which
            return
        pos = self.position
        paused = self.state == "paused"
        self.play(which, start_sec=pos)
        if paused:
            self.state = "paused"

    def set_gain(self, g):
        self.gain = float(np.clip(g, 0.0, 1.0))

    # -------------------------------------------------------------- status
    @property
    def position(self):
        with self._lock:
            return self._pos / self._buf_rate if self._buf is not None else 0.0

    @property
    def duration(self):
        with self._lock:
            return len(self._buf) / self._buf_rate if self._buf is not None else 0.0

    def poll(self):
        """Call from the UI loop: notices the end of the recording and releases the stream."""
        if self._ended and self.state != "stopped":
            self.stop()
            return True
        return False

    # -------------------------------------------------------------- internals
    @staticmethod
    def _resample(x, r_in, r_out):
        n_out = int(len(x) * r_out / r_in)
        return np.interp(np.arange(n_out) * (r_in / r_out), np.arange(len(x)), x).astype(np.float32)

    def _callback(self, outdata, frames, time_info, status):
        with self._lock:
            buf, pos = self._buf, self._pos
            if buf is None or self.state == "paused":
                outdata.fill(0)
                return
            chunk = buf[pos:pos + frames]
            outdata[:len(chunk), 0] = chunk * self.gain
            if len(chunk) < frames:
                outdata[len(chunk):, 0] = 0
                self._ended = True
                self._pos = len(buf)
                return
            self._pos = pos + frames
