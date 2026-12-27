"""Headless tests for the dashboard core (no display, no hardware, no audio device).
Run:  python -m unittest discover -s tests -v      (from the anc_dashboard folder)"""
import os, sys, threading, time, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import numpy as np
from store import SampleStore
import analysis
from sources import PacketParser, DemoSource, SerialSource
from playback import Player

FS = 16000


def make_packets(e1, d):
    e1 = np.asarray(e1, dtype=np.int16).view(np.uint16)
    d = np.asarray(d, dtype=np.int16).view(np.uint16)
    out = bytearray()
    for a, b in zip(e1, d):
        out += bytes([0xAA, a >> 8, a & 255, b >> 8, b & 255])
    return bytes(out)


class StoreTests(unittest.TestCase):
    def test_append_and_drop_oldest(self):
        s = SampleStore(10)
        s.append(np.arange(6), np.arange(6) * 2)
        s.append(np.arange(6, 12), np.arange(6, 12) * 2)
        self.assertEqual(s.n, 10)
        self.assertEqual(s.dropped, 2)
        self.assertEqual(list(s.orig), list(range(2, 12)))
        self.assertEqual(list(s.enh), [2 * v for v in range(2, 12)])
        self.assertEqual(s.total, 12)

    def test_huge_chunk_and_truncate(self):
        s = SampleStore(5)
        s.append(np.arange(20), np.arange(20))
        self.assertEqual(list(s.orig), [15, 16, 17, 18, 19])
        self.assertEqual(s.total, 20)
        s2 = SampleStore(100)
        s2.append(np.ones(50), np.ones(50))
        s2.truncate_total(30)
        self.assertEqual(s2.n, 30)
        s2.clear()
        self.assertEqual((s2.n, s2.dropped), (0, 0))


class AnalysisTests(unittest.TestCase):
    def setUp(self):
        t = np.arange(FS * 2) / FS
        rng = np.random.default_rng(1)
        self.voice = 0.5 * np.sin(2 * np.pi * 220 * t)
        self.o = self.voice + 0.25 * np.sin(2 * np.pi * 1100 * t) + rng.normal(0, 0.1, len(t))
        self.e = self.voice + 0.025 * np.sin(2 * np.pi * 1100 * t) + rng.normal(0, 0.01, len(t))

    def test_full_scale_sine_reads_0_dB(self):
        t = np.arange(FS) / FS
        f, db = analysis.spectrum(np.sin(2 * np.pi * 1000 * t), FS)
        self.assertAlmostEqual(f[np.argmax(db)], 1000, delta=8)
        self.assertAlmostEqual(db.max(), 0.0, delta=0.6)

    def test_kpis(self):
        r = analysis.analyze(self.o, self.e, FS)
        self.assertAlmostEqual(r["dom_hz"], 220, delta=10)                 # the voice is the dominant tone
        self.assertLess(abs(r["dom_kept_db"]), 0.5)                         # ... and it is preserved
        self.assertAlmostEqual(r["att_hz"], 1100, delta=12)                 # the interferer is what got removed
        self.assertAlmostEqual(r["att_db"], 20.0, delta=1.5)                # 0.25 -> 0.025 = 20 dB
        self.assertGreater(r["reduction_db"], 1.0)
        self.assertGreater(r["floor_delta_db"], 15.0)                       # noise floor 0.1 -> 0.01 rms
        self.assertAlmostEqual(r["rms_o"], np.sqrt(0.5 ** 2 / 2 + 0.25 ** 2 / 2 + 0.01), delta=0.01)

    def test_degenerate_inputs(self):
        self.assertIsNone(analysis.analyze(np.zeros(10), np.zeros(10), FS))
        r = analysis.analyze(np.zeros(4000), np.zeros(4000), FS)             # digital silence must not blow up
        self.assertTrue(np.isfinite(r["reduction_db"]))

    def test_envelope_keeps_peaks(self):
        x = np.zeros(100000, dtype=np.float32)
        x[54321] = 1.0
        t, y = analysis.envelope(x, 0, len(x), max_pts=1000)
        self.assertLessEqual(len(y), 2100)
        self.assertEqual(float(y.max()), 1.0)                                # a single spike survives decimation


class ParserTests(unittest.TestCase):
    def setUp(self):
        rng = np.random.default_rng(3)
        self.e1 = (rng.integers(-30000, 30000, 4000)).astype(np.int16)
        self.d = (rng.integers(-30000, 30000, 4000)).astype(np.int16)
        self.stream = make_packets(self.e1, self.d)

    def collect(self, p, chunks):
        o, e = [], []
        for c in chunks:
            r = p.feed(c)
            if r is not None:
                o.append(r[0]); e.append(r[1])
        return np.concatenate(o), np.concatenate(e)

    def test_clean_stream_odd_chunking(self):
        p = PacketParser()
        cuts = [0, 3, 11, 12, 1000, 1001, 7777, len(self.stream)]
        o, e = self.collect(p, [self.stream[a:b] for a, b in zip(cuts, cuts[1:])])
        self.assertEqual(len(o), 4000)
        np.testing.assert_array_equal(np.round(o * 32768).astype(np.int16), self.d)
        np.testing.assert_array_equal(np.round(e * 32768).astype(np.int16), self.e1)
        self.assertEqual(p.resyncs, 0)

    def test_lock_after_garbage_prefix(self):
        p = PacketParser()
        o, e = self.collect(p, [bytes([1, 2, 0xAA, 3, 4, 5, 6, 0xAA]) + self.stream])
        self.assertEqual(len(o), 4000)
        np.testing.assert_array_equal(np.round(o * 32768).astype(np.int16), self.d)

    def test_resync_after_lost_bytes(self):
        p = PacketParser()
        bad = self.stream[:5 * 1000] + self.stream[5 * 1000 + 2:]            # 2 bytes vanish mid-stream
        o, e = self.collect(p, [bad[i:i + 512] for i in range(0, len(bad), 512)])
        self.assertGreaterEqual(p.resyncs, 1)
        self.assertGreater(len(o), 3900)
        # samples after the glitch are intact again: compare the tail
        np.testing.assert_array_equal(np.round(o[-1500:] * 32768).astype(np.int16), self.d[-1500:])
        self.assertTrue(p.locked)

    def test_negative_values_and_scale(self):
        p = PacketParser()
        o, e = p.feed(make_packets([-32768, 32767, -1], [16384, -16384, 0]) * 3)
        self.assertAlmostEqual(float(e[0]), -1.0)
        self.assertAlmostEqual(float(o[0]), 0.5)
        self.assertAlmostEqual(float(o[1]), -0.5)


class FakeSerial:
    """Minimal pyserial stand-in fed from a queue of byte strings."""
    def __init__(self, port, baud, timeout=0):
        self.chunks, self.closed = [], False
    @property
    def in_waiting(self):
        return sum(len(c) for c in self.chunks)
    def read(self, n):
        if self.chunks:
            c = self.chunks.pop(0)
            if len(c) > n:
                self.chunks.insert(0, c[n:]); c = c[:n]
            return c
        time.sleep(0.005)
        return b""
    def reset_input_buffer(self): pass
    def close(self): self.closed = True


class FakeSerialModule:
    last = None
    def Serial(self, port, baud, timeout=0):
        FakeSerialModule.last = FakeSerial(port, baud, timeout)
        return FakeSerialModule.last


class SourceTests(unittest.TestCase):
    def test_serial_source_streams_only_when_enabled(self):
        got = []
        src = SerialSource("COMX", 921600, lambda o, e: got.append((o, e)), serial_module=FakeSerialModule())
        src.open()
        ser = FakeSerialModule.last
        pk = make_packets(np.arange(200), np.arange(200) + 1000)
        ser.chunks.append(pk[:500]); time.sleep(0.15)
        self.assertEqual(len(got), 0)                         # not enabled: dropped, but link stats still run
        self.assertTrue(src.stats()["locked"])
        src.enabled = True
        ser.chunks.append(pk[500:]); time.sleep(0.15)
        src.close()
        self.assertTrue(ser.closed)
        self.assertGreater(sum(len(o) for o, _ in got), 0)

    def test_serial_error_is_reported(self):
        errs = []
        src = SerialSource("COMX", 921600, lambda o, e: None, on_error=errs.append, serial_module=FakeSerialModule())
        src.open()
        FakeSerialModule.last.read = lambda n: (_ for _ in ()).throw(OSError("device unplugged"))
        time.sleep(0.15)
        self.assertEqual(errs, ["device unplugged"])
        src.close()

    def test_demo_source_rate(self):
        n = [0]
        src = DemoSource(lambda o, e: n.__setitem__(0, n[0] + len(o)), rate=16000)
        src.enabled = True
        src.open(); time.sleep(1.0); src.close()
        self.assertAlmostEqual(n[0], 16000, delta=1500)          # paced in real time


class FakeStream:
    def __init__(self, samplerate, channels, dtype, callback):
        self.rate, self.cb, self.active = samplerate, callback, True
    def start(self): pass
    def stop(self): self.active = False
    def close(self): pass


class FakeSD:
    def __init__(self, fail_rates=()):
        self.fail_rates, self.opened = set(fail_rates), []
    def OutputStream(self, samplerate, channels, dtype, callback):
        if samplerate in self.fail_rates:
            raise OSError("unsupported rate %d" % samplerate)
        self.opened.append(samplerate)
        s = FakeStream(samplerate, channels, dtype, callback)
        self.last = s
        return s


def pull(player, sd, frames):
    out = np.zeros((frames, 1), dtype=np.float32)
    sd.last.cb(out, frames, None, None)
    return out[:, 0]


class PlayerTests(unittest.TestCase):
    def setUp(self):
        self.o = np.linspace(-0.5, 0.5, 8000, dtype=np.float32)
        self.e = np.linspace(0.5, -0.5, 8000, dtype=np.float32)
        self.sd = FakeSD()
        self.p = Player(lambda w: self.o if w == "original" else self.e, lambda: 8000, sd_module=self.sd)

    def test_play_ab_switch_seek_pause_end(self):
        self.p.play("original")
        np.testing.assert_allclose(pull(self.p, self.sd, 100), self.o[:100])
        self.p.switch("enhanced")                                  # same position, other channel
        np.testing.assert_allclose(pull(self.p, self.sd, 100), self.e[100:200], atol=1e-6)
        self.p.toggle_pause()
        self.assertTrue(np.all(pull(self.p, self.sd, 50) == 0))
        pos = self.p.position
        self.p.toggle_pause()
        self.p.seek(0.5)
        self.assertAlmostEqual(self.p.position, 0.5 * len(self.e) / 8000, delta=0.001)
        pull(self.p, self.sd, 50)
        self.p.seek(1.0)
        pull(self.p, self.sd, 64); pull(self.p, self.sd, 64)
        self.assertTrue(self.p.poll())                             # ran off the end -> stream released
        self.assertEqual(self.p.state, "stopped")

    def test_gain_and_start_offset(self):
        self.p.set_gain(0.5)
        self.p.play("original", start_sec=0.25)
        np.testing.assert_allclose(pull(self.p, self.sd, 10), self.o[2000:2010] * 0.5, atol=1e-6)

    def test_falls_back_to_48k_resampled(self):
        sd = FakeSD(fail_rates={8000})
        p = Player(lambda w: self.o, lambda: 8000, sd_module=sd)
        p.play("original")
        self.assertEqual(sd.opened, [48000])
        self.assertAlmostEqual(p.duration, 1.0, delta=0.01)       # duration preserved after resampling

    def test_no_recording_and_missing_backend(self):
        with self.assertRaises(RuntimeError):
            Player(lambda w: np.array([], dtype=np.float32), lambda: 8000, sd_module=self.sd).play("original")
        broken = Player(lambda w: self.o, lambda: 8000)
        broken._sounddevice = lambda: None
        with self.assertRaises(RuntimeError):
            broken.play("original")


if __name__ == "__main__":
    unittest.main()
