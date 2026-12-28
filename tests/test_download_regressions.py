import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from concurrent.futures import ThreadPoolExecutor
from core.downloader import M3U8Downloader
from core.queue import DownloadQueue

class DownloadRegressionTests(unittest.TestCase):
    def bare(self, root):
        d = M3U8Downloader.__new__(M3U8Downloader)
        d.download_dir = Path(root)
        d.output_filename = "same"
        d.max_workers = 3
        d.log_prefix = ""
        return d

    def test_sequential_ranges_are_frozen_before_workers(self):
        with tempfile.TemporaryDirectory() as root:
            d = self.bare(root)
            observed = {}
            def worker(segment, base_uri, temp_dir, idx, seq, byte_range):
                if idx == 0:
                    time.sleep(0.03)
                observed[idx] = byte_range
                return Path(temp_dir) / str(idx), idx
            d._process_segment = worker
            segs = [SimpleNamespace(uri="one.ts", byterange=s) for s in ["3@4","2","5"]]
            _, failed = d._download_segments(segs, "https://mock.invalid/", Path(root), lambda *_: None)
            self.assertEqual(failed, [])
            self.assertEqual(observed, {0:(3,4), 1:(2,7), 2:(5,9)})

    def test_output_filename_collision_is_never_overwritten(self):
        with tempfile.TemporaryDirectory() as root:
            d1, d2 = self.bare(root), self.bare(root)
            d1._remux_if_ts = d2._remux_if_ts = lambda _: None
            a, b = Path(root)/"a.bin", Path(root)/"b.bin"
            a.write_bytes(b"AAA"); b.write_bytes(b"BBB")
            old = Path(root)/"same.mp4"; old.write_bytes(b"old")
            with ThreadPoolExecutor(max_workers=2) as pool:
                f1, f2 = pool.submit(d1._merge_files, [a]), pool.submit(d2._merge_files, [b])
                p1, p2 = f1.result(), f2.result()
            self.assertNotEqual(p1, p2)
            self.assertEqual(old.read_bytes(), b"old")
            self.assertEqual({p1.read_bytes(),p2.read_bytes()}, {b"AAA",b"BBB"})

    def test_background_queue_returns_to_idle(self):
        gate = threading.Event()
        class Fake:
            def __init__(self, *args, **kwargs): pass
            def run(self, progress_callback=None):
                gate.wait(2)
                return "synthetic", None
        with patch("core.queue.M3U8Downloader", Fake):
            q = DownloadQueue(show_progress=False)
            q.add("https://mock.invalid")
            results = q.run(wait=False)
            self.assertTrue(q.is_running())
            gate.set()
            list(results)
            deadline = time.monotonic() + 2
            while q.is_running() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertFalse(q.is_running())
            self.assertEqual(q.get_tasks()[0]["state"], "done")
            q.add("https://mock.invalid/next")
            q.run(wait=True)
            self.assertFalse(q.is_running())

if __name__ == "__main__":
    unittest.main()
