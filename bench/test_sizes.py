"""Checks for the size table and its stream validation.

The regression checks fail when the strict size boundary or the decoded byte,
end-of-stream, or trailing-data checks are removed. The file checks fail when
the folder check, positive byte-count check, or "not a size table" message in
sizes.py is removed, or when a file without the column kind or without any
nim_bytes_ column is taken for a table of another version. The old-table checks
fail when such a table is called "not a size table". The level check fails when a
level is left out of LEVELS. The accepted checks fail when the kind check, either
level check, the limit, the call of accepted_limits in main or its limits' way to
show_table is removed. The entry check fails when an entry of ACCEPTED is changed
or lost.
"""

import subprocess
import sys
import tempfile
import unittest
import zlib
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from sizecorpus import KINDS

import sizes
from sizes import (
    ACCEPTED,
    HEADER,
    LEVELS,
    accepted_limits,
    checked_size,
    percentages,
    read_baseline,
    show_table,
)


class SizesTest(unittest.TestCase):
    def test_levels(self):
        for level in (1, 2, 3, 4, 5, 6, 8, 9):
            self.assertIn(f"nim_bytes_{level}", HEADER)

    def test_threshold(self):
        self.assertEqual(percentages(201, 200, None), ("100.50", "", ""))
        self.assertEqual(percentages(200, 200, None), ("100.00", "", ""))
        self.assertEqual(percentages(20_101, 20_000, None), ("100.50", "*", ""))

    def test_limit(self):
        self.assertEqual(percentages(201, 200, None, 400), ("100.50", "", ""))
        self.assertEqual(percentages(10_400, 10_000, None, 400), ("104.00", "+", ""))
        self.assertEqual(percentages(10_401, 10_000, None, 400), ("104.01", "*", ""))

    def test_accepted_marks(self):
        # CSV is accepted at level 3 only; JSON is not in the list.
        totals = {
            kind: {level: (10_300, 10_000) for level in LEVELS} for kind in ("CSV", "JSON")
        }
        with redirect_stdout(StringIO()) as console:
            rows = show_table(totals, None, accepted_limits((("CSV", (3,), 400),)))
        marks = [row[HEADER.index("over_target_3")] for row in rows]
        self.assertEqual(marks, [2, 1])
        self.assertEqual(rows[0][HEADER.index("over_target_4")], 1)
        self.assertEqual(console.getvalue().count("103.00%+"), 1)
        self.assertIn("Of 16 kind/level pairs: 15 missed, 1 accepted.", console.getvalue())

    def test_wrong_entry(self):
        for entry, message in (
            (("Csv", (3,), 400), "'Csv': no such kind"),
            (("CSV", (3, 7), 400), "'CSV': no such level"),
            (("CSV", (), 400), "'CSV': no such level"),
        ):
            with self.subTest(entry=entry):
                with self.assertRaisesRegex(ValueError, message):
                    accepted_limits((entry,))

    def test_accepted_entries(self):
        # A change to an entry needs a decision, not only a new number here.
        held = (
            ("float32 columns", (6, 9), 59),
            ("float64 table", (4, 5), 400),
            ("float64 table", (6,), 59),
            ("float64 table", (8,), 123),
            ("float64 table", (9,), 85),
            ("STL triangles", (6, 8), 150),
            ("CSV", (3,), 400),
            ("integers as text", (3,), 400),
            ("DNA random", (3,), 400),
            ("DNA repeats", (3,), 400),
            ("records 24B", (3,), 400),
        )
        self.assertEqual(ACCEPTED, held)

    def test_main_uses_list(self):
        totals = {level: (10_300, 10_000) for level in LEVELS}
        with patch.object(sizes, "measure", return_value=totals):
            with patch.object(sys, "argv", ["sizes.py", "no-such-worker"]):
                with redirect_stdout(StringIO()) as console:
                    sizes.main()
                accepted = sum(len(levels) for _, levels, limit in ACCEPTED if limit >= 300)
                self.assertIn(f" {accepted} accepted.", console.getvalue())
                # A wrong entry is refused before anything is measured.
                with patch.object(sizes, "ACCEPTED", (("Csv", (3,), 400),)):
                    sizes.measure.reset_mock()
                    with self.assertRaisesRegex(ValueError, "no such kind"):
                        sizes.main()
                    sizes.measure.assert_not_called()

    def test_comparison(self):
        self.assertEqual(percentages(900, 800, 1000), ("112.50", "*", "-10.00"))
        self.assertEqual(percentages(1100, 1200, 1000), ("91.67", "", "+10.00"))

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
                rows = show_table(totals, None, {})
            self.assertIn(f" {len(KINDS) * len(LEVELS)} missed, 0 accepted.", console.getvalue())
            file.write_text(
                "\n".join("\t".join(map(str, row)) for row in [HEADER, *reversed(rows)]) + "\n",
                encoding="utf-8",
            )
            baseline = read_baseline(file)
            self.assertEqual(baseline["JSON", 8], 108)
            with redirect_stdout(StringIO()) as console:
                show_table(totals, baseline, {})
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
            for content in (
                b"",
                b"name\tbytes\nText\t1\n",
                b"kind\nText\n",
                b"name\tnim_bytes_1\nText\t1\n",
                b"\xff\xfe",
            ):
                with self.subTest(content=content):
                    file.write_bytes(content)
                    with self.assertRaisesRegex(ValueError, "other.tsv: not a size table$"):
                        read_baseline(file)

    def test_old_table(self):
        # A table from before levels 2 to 5 were added has no columns for them.
        totals = {kind: {level: (100 + level, 100) for level in LEVELS} for kind in KINDS}
        with redirect_stdout(StringIO()):
            rows = show_table(totals, None, {})
        keep = [i for i, name in enumerate(HEADER) if name[-2:] not in ("_2", "_3", "_4", "_5")]
        lines = [[HEADER[i] for i in keep], *([row[i] for i in keep] for row in rows)]
        scratch = Path(__file__).resolve().parent.parent / ".scratch"
        scratch.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as work:
            file = Path(work) / "old.tsv"
            file.write_text(
                "\n".join("\t".join(map(str, line)) for line in lines) + "\n",
                encoding="utf-8",
            )
            message = (
                f"{file}: no column nim_bytes_2; "
                "the table is from another version of bench/sizes.py"
            )
            with self.assertRaises(ValueError) as caught:
                read_baseline(file)
            self.assertEqual(str(caught.exception), message)
            # The command line reaches the same message, before any measuring.
            result = subprocess.run(
                [sys.executable, "-B", str(Path(sizes.__file__)), "no-such-worker", str(file)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr, f"sizes: {message}\n")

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
