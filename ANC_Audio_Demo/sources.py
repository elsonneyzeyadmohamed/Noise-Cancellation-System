"""Data sources: simulated demo signal and the FPGA UART audio stream (uart_audio_tx.v packets)."""
import threading
import time

import numpy as np

HEADER = 0xAA
FRAME = 5            # AA, E1 msb, E1 lsb, D msb, D lsb   (uart_audio_tx.v)
LOCK_FRAMES = 3      # consecutive headers needed to declare sync


class PacketParser:
    """Resynchronising parser for the 5-byte audio packets.

    The packet has no checksum and 0xAA may also appear in the data, so sync is only declared after
    ``LOCK_FRAMES`` headers in a row, and lost again as soon as a frame does not start with 0xAA.
    Samples are signed 16-bit and returned as float32 in [-1, 1) (1.0 = full scale).
    """

    def __init__(self):
        self.buf = bytearray()
        self.locked = False
        self.packets = 0
        self.bytes = 0
        self.resyncs = 0
        self.discarded = 0

    def reset_stats(self):
        self.packets = self.bytes = self.resyncs = self.discarded = 0

    def feed(self, data):
        """Returns (orig, enh) float32 arrays for the complete packets, or None."""
        self.buf += data
        self.bytes += len(data)
        outs_o, outs_e = [], []
        while True:
            if not self.locked:
                idx = self._find_lock()
                if idx < 0:
                    break
                if idx:
                    self.discarded += idx
                    del self.buf[:idx]
                self.locked = True
            m = len(self.buf) // FRAME
            if m == 0:
                break
            arr = np.frombuffer(bytes(self.buf[:m * FRAME]), dtype=np.uint8).reshape(m, FRAME)
            bad = np.flatnonzero(arr[:, 0] != HEADER)
            good = int(bad[0]) if len(bad) else m
            if good:
                g = arr[:good]
                e1 = ((g[:, 1].astype(np.uint16) << 8) | g[:, 2]).astype(np.int16)
                d = ((g[:, 3].astype(np.uint16) << 8) | g[:, 4]).astype(np.int16)
                outs_e.append(e1.astype(np.float32) / 32768.0)
                outs_o.append(d.astype(np.float32) / 32768.0)
                self.packets += good
                del self.buf[:good * FRAME]
            if len(bad):                       # frame boundary lost: drop a byte and look for sync again
                self.locked = False
                self.resyncs += 1
                self.discarded += 1
                del self.buf[:1]
                continue
            break
        if not outs_o:
            return None
        return np.concatenate(outs_o), np.concatenate(outs_e)

    def _find_lock(self):
        need = FRAME * (LOCK_FRAMES - 1) + 1
        n = len(self.buf)
        if n < need:
            return -1
        a = np.frombuffer(bytes(self.buf), dtype=np.uint8)
        ok = np.ones(n - need + 1, dtype=bool)
        for j in range(LOCK_FRAMES):
            ok &= a[j * FRAME:j * FRAME + n - need + 1] == HEADER
        hit = np.flatnonzero(ok)
        if len(hit):
            return int(hit[0])
        keep = need - 1                         # nothing yet: keep only a tail that could start a lock
        self.discarded += n - keep
        del self.buf[:n - keep]
        return -1


class DemoSource:
    """Simulated recording: a 220 Hz voice-like tone plus a 1.1 kHz interferer and noise that the
    'enhanced' channel suppresses (same synthetic signal the original dashboard used)."""

    def __init__(self, sink, rate=16000, chunk=320):
        self.sink, self.rate, self.chunk = sink, rate, chunk
        self.enabled = False
        self.error = None
        self._stop = threading.Event()
        self._t = None

    def open(self):
        self._stop.clear()
        self._t = threading.Thread(target=self._run, daemon=True)
        self._t.start()

    def close(self):
        self._stop.set()
        if self._t:
            self._t.join(timeout=1.0)

    def stats(self):
        return {"locked": True, "packets": 0, "bytes": 0, "resyncs": 0, "discarded": 0, "rate": self.rate}

    def _run(self):
        rng = np.random.default_rng()
        n, t = self.chunk, 0.0
        nxt = time.perf_counter()
        while not self._stop.is_set():
            x = t + np.arange(n) / self.rate
            tone = 0.48 * np.sin(2 * np.pi * 220 * x)
            orig = tone + 0.22 * np.sin(2 * np.pi * 1100 * x) + rng.normal(0, 0.22, n)
            enh = tone + 0.035 * np.sin(2 * np.pi * 1100 * x) + rng.normal(0, 0.035, n)
            if self.enabled:
                self.sink(orig.astype(np.float32), enh.astype(np.float32))
            t += n / self.rate
            nxt += n / self.rate
            delay = nxt - time.perf_counter()
            if delay > 0:
                time.sleep(delay)
            elif delay < -0.5:
                nxt = time.perf_counter()


class SerialSource:
    """Reads the FPGA audio stream from a serial port in a background thread.

    The port is read continuously while connected (so link statistics and the sync indicator work);
    samples are only forwarded to ``sink`` while ``enabled`` is True.
    """

    def __init__(self, port, baud, sink, on_error=None, serial_module=None):
        self.port, self.baud, self.sink, self.on_error = port, int(baud), sink, on_error
        self.enabled = False
        self.error = None
        self.parser = PacketParser()
        self._serial_module = serial_module
        self._ser = None
        self._stop = threading.Event()
        self._t = None
        self._rate = 0.0
        self._win_t = time.perf_counter()
        self._win_n = 0

    def open(self):
        if self._serial_module is None:
            import serial                      # imported lazily so Demo Mode works without pyserial
            self._serial_module = serial
        self._ser = self._serial_module.Serial(self.port, self.baud, timeout=0.05)
        try:
            self._ser.reset_input_buffer()
        except Exception:
            pass
        self._stop.clear()
        self._t = threading.Thread(target=self._run, daemon=True)
        self._t.start()

    def close(self):
        self._stop.set()
        if self._t:
            self._t.join(timeout=1.0)
        try:
            if self._ser:
                self._ser.close()
        except Exception:
            pass

    def stats(self):
        p = self.parser
        return {"locked": p.locked, "packets": p.packets, "bytes": p.bytes, "resyncs": p.resyncs,
                "discarded": p.discarded, "rate": self._rate}

    def _run(self):
        while not self._stop.is_set():
            try:
                waiting = getattr(self._ser, "in_waiting", 0) or 1
                data = self._ser.read(min(waiting, 65536))
            except Exception as exc:           # unplugged cable, port closed, ...
                self.error = str(exc)
                if self.on_error:
                    self.on_error(self.error)
                return
            if not data:
                continue
            res = self.parser.feed(data)
            if res is None:
                continue
            self._win_n += len(res[0])
            now = time.perf_counter()
            if now - self._win_t >= 1.0:
                self._rate = self._win_n / (now - self._win_t)
                self._win_t, self._win_n = now, 0
            if self.enabled:
                self.sink(res[0], res[1])
