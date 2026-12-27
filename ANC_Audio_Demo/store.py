"""Growable sample buffer shared by the live view, analysis, playback and WAV export."""
import numpy as np


class SampleStore:
    """Two aligned float32 channels (original d_q, enhanced e1_out).

    Keeps at most ``capacity`` samples. When a live stream runs longer, the oldest samples are
    dropped and ``dropped`` counts them, so absolute stream time stays correct.
    """

    def __init__(self, capacity):
        self.capacity = int(capacity)
        self._o = np.zeros(self.capacity, dtype=np.float32)
        self._e = np.zeros(self.capacity, dtype=np.float32)
        self.n = 0
        self.dropped = 0

    def clear(self):
        self.n = 0
        self.dropped = 0

    @property
    def orig(self):
        return self._o[:self.n]

    @property
    def enh(self):
        return self._e[:self.n]

    @property
    def total(self):
        """Samples received since the last clear (including dropped ones)."""
        return self.n + self.dropped

    def append(self, o, e):
        o = np.asarray(o, dtype=np.float32)
        e = np.asarray(e, dtype=np.float32)
        m = min(len(o), len(e))
        if m == 0:
            return
        o, e = o[:m], e[:m]
        if m >= self.capacity:                       # chunk alone fills the buffer
            self.dropped += self.n + (m - self.capacity)
            self._o[:] = o[-self.capacity:]
            self._e[:] = e[-self.capacity:]
            self.n = self.capacity
            return
        over = self.n + m - self.capacity
        if over > 0:                                 # make room by discarding the oldest samples
            keep = self.n - over
            self._o[:keep] = self._o[over:self.n]
            self._e[:keep] = self._e[over:self.n]
            self.n = keep
            self.dropped += over
        self._o[self.n:self.n + m] = o
        self._e[self.n:self.n + m] = e
        self.n += m

    def truncate_total(self, total):
        """Keep exactly ``total`` samples counted from the start of the recording."""
        keep = max(0, int(total) - self.dropped)
        if keep < self.n:
            self.n = keep
