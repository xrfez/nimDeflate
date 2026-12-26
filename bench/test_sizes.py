"""Checks for the size table and its stream validation.

The regression checks fail when the strict size boundary or the decoded byte,
end-of-stream, or trailing-data checks are removed. The file checks fail when
the folder check, positive byte-count check, or "not a size table" message in
sizes.py is removed. The level check fails when a level is left out of LEVELS.
"""

import subprocess
import sys
import tempfile
import unittest
import zlib
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path

from sizecorpus import KINDS

from sizes import HEADER, LEVELS, checked_size, percentages, read_baseline, show_table


class SizesTest(unittest.TestCase):
    def test_levels(self):
        for level in (1, 2, 3, 4, 5, 6, 8, 9):
            self.assertIn(f"nim_bytes_{level}", HEADER)

    def test_threshold(self):
        self.assertEqual(percentages(201, 200, None), ("100.50", False, ""))
        self.assertEqual(percentages(200, 200, None), ("100.00", False, ""))
        self.assertEqual(percentages(20_101, 20_000, None), ("100.50", True, ""))

    def test_comparison(self):
        self.assertEqual(percentages(900, 800, 1000), ("112.50", True, "-10.00"))
        self.assertEqual(percentages(1100, 1200, 1000), ("91.67", False, "+10.00"))

    def test_round_trip(self):
        raw = b"sample"
        packed = zlib.compress(raw)
        self.assertEqual(checked_size(packed, raw, "sample", 6, 0, "Nim"), len(packed))
        for stream, original in (
            (packed, b"wrong!"),
            (packed[:-1], raw),
            (packed + b"extra", raw),
        ):
            with self.subTest(stream=stream, original=original):
                with self.assertRaisesRegex(ValueError, "sample, level 6, seed 0, Nim: round trip"):
                    checked_size(stream, original, "sample", 6, 0, "Nim")

    def test_baseline(self):
        # Exercise row ordering and exact byte counts through the TSV schema.
        totals = {kind: {level: (100 + level, 100) for level in LEVELS} for kind in KINDS}
        scratch = Path(__file__).resolve().parent.parent / ".scratch"
        scratch.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as work:
            file = Path(work) / "baseline.tsv"
            with redirect_stdout(StringIO()) as console:
                rows = show_table(totals, None)
            self.assertIn(f"{len(KINDS) * len(LEVELS)} of ", console.getvalue())
            file.write_text(
                "\n".join("\t".join(map(str, row)) for row in [HEADER, *reversed(rows)]) + "\n",
                encoding="utf-8",
            )
            baseline = read_baseline(file)
            self.assertEqual(baseline["JSON", 8], 108)
            with redirect_stdout(StringIO()) as console:
                show_table(totals, baseline)
            self.assertIn("+0.00%", console.getvalue())
            for count in (0, -1):
                with self.subTest(count=count):
                    row = rows[-1].copy()
                    row[HEADER.index("nim_bytes_8")] = count
                    file.write_text(
                        "\n".join("\t".join(map(str, entry)) for entry in [HEADER, *rows[:-1], row])
                        + "\n",
                        encoding="utf-8",
                    )
                    with self.assertRaisesRegex(ValueError, "baseline.tsv: not a size table"):
                        read_baseline(file)

    def test_wrong_file(self):
        scratch = Path(__file__).resolve().parent.parent / ".scratch"
        scratch.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as work:
            file = Path(work) / "other.tsv"
            for content in (b"", b"name\tbytes\nText\t1\n", b"kind\nText\n", b"\xff\xfe"):
                with self.subTest(content=content):
                    file.write_bytes(content)
                    with self.assertRaisesRegex(ValueError, "other.tsv: not a size table"):
                        read_baseline(file)

    def test_wrong_folder(self):
        # The worker does not exist: reaching a measurement would give another message.
        here = Path(__file__).resolve().parent
        file = here / "no-such-folder" / "sizes.tsv"
        result = subprocess.run(
            [sys.executable, "-B", str(here / "sizes.py"), "no-such-worker", str(file)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr, f"sizes: {file}: no such folder\n")


if __name__ == "__main__":
    unittest.main()
