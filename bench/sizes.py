"""Compare zlib-format sizes over three seeds of each generated input."""

import argparse
import csv
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

from sizecorpus import KINDS, CorpusRandom

LEVELS = (1, 2, 3, 4, 5, 6, 8, 9)
SEEDS = (0, 1, 2)
COLUMNS = ("nim_bytes", "zlib_bytes", "size_pct", "over_target", "change_pct")
HEADER = ["kind"] + [f"{column}_{level}" for level in LEVELS for column in COLUMNS]
# Totals that may be more than 0.5% larger than zlib's: the kind, its levels and the
# limit in hundredths of a percent.
ACCEPTED = (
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
# The TSV's number for each mark: within 0.5%, a miss, accepted.
MARKS = {"": 0, "*": 1, "+": 2}


def save_raw(path, records):
    # Use the timing worker's length-prefixed input format.
    with path.open("wb") as out:
        for record in records:
            out.write(f"{len(record)}\n".encode("ascii"))
            out.write(record)


def checked_size(packed, raw, kind, level, seed, side):
    decoder = zlib.decompressobj()
    try:
        decoded = decoder.decompress(packed)
    except zlib.error as err:
        raise ValueError(f"{kind}, level {level}, seed {seed}, {side}: {err}") from err
    if decoded != raw or not decoder.eof or decoder.unused_data:
        raise ValueError(f"{kind}, level {level}, seed {seed}, {side}: round trip failed")
    return len(packed)


def measure(worker, directory, kind, generate):
    records = [generate(CorpusRandom(seed)) for seed in SEEDS]
    save_raw(directory / "raw", records)
    totals = {}
    for level in LEVELS:
        subprocess.run([worker, "--size-worker", str(directory), str(level)], check=True)
        nim_bytes = zlib_bytes = 0
        for index, (seed, raw) in enumerate(zip(SEEDS, records)):
            packed = (directory / f"nim-{index}").read_bytes()
            nim_bytes += checked_size(packed, raw, kind, level, seed, "nimDeflate")
            packed = zlib.compress(raw, level)
            zlib_bytes += checked_size(packed, raw, kind, level, seed, "zlib")
        totals[level] = (nim_bytes, zlib_bytes)
    return totals


def missing_column(columns):
    # Only a size table can lack a level: one written when LEVELS was another list.
    if "kind" not in columns or not any(name.startswith("nim_bytes_") for name in columns):
        return None
    needed = (f"nim_bytes_{level}" for level in LEVELS)
    return next((name for name in needed if name not in columns), None)


def read_baseline(path):
    missing = None
    try:
        with path.open(encoding="utf-8", newline="") as source:
            reader = csv.DictReader(source, delimiter="\t")
            missing = missing_column(reader.fieldnames or [])
            rows = {row["kind"]: row for row in reader}
        sizes = {
            (kind, level): int(rows[kind][f"nim_bytes_{level}"])
            for kind in KINDS for level in LEVELS
        }
        if any(size <= 0 for size in sizes.values()):
            raise ValueError("byte counts must be positive")
        return sizes
    except (csv.Error, KeyError, TypeError, ValueError) as err:
        if missing is not None:
            raise ValueError(
                f"{path}: no column {missing}; "
                "the table is from another version of bench/sizes.py"
            ) from err
        # Missing or invalid byte counts, short lines, and non-text input.
        raise ValueError(f"{path}: not a size table") from err


def accepted_limits(accepted):
    # A mistyped entry would otherwise accept nothing and say nothing.
    limits = {}
    for kind, levels, limit in accepted:
        if kind not in KINDS:
            raise ValueError(f"accepted {kind!r}: no such kind")
        if not levels or not set(levels) <= set(LEVELS):
            raise ValueError(f"accepted {kind!r}: no such level in {levels}")
        for level in levels:
            limits[kind, level] = limit
    return limits


def percentages(nim_bytes, zlib_bytes, previous, limit=None):
    # Compare integer sizes before rounding the displayed percentage.
    mark = ""
    if 200 * nim_bytes > 201 * zlib_bytes:
        within = limit is not None and 10_000 * nim_bytes <= (10_000 + limit) * zlib_bytes
        mark = "+" if within else "*"
    ratio = f"{100 * nim_bytes / zlib_bytes:.2f}"
    change = "" if previous is None else f"{100 * (nim_bytes - previous) / previous:+.2f}"
    return ratio, mark, change


def show_table(results, baseline, limits):
    headings = "".join(
        f"{'L' + str(level):>9}" + ("     change" if baseline is not None else "")
        for level in LEVELS
    )
    print("nimDeflate size as % of Python zlib")
    print("More than 0.5% larger: * a miss, + within its accepted limit")
    print(f"{'Kind':<18}{headings}")
    rows = []
    counts = dict.fromkeys(MARKS, 0)
    for kind, totals in results.items():
        row = [kind]
        line = f"{kind:<18}"
        for level, (nim_bytes, zlib_bytes) in totals.items():
            previous = baseline[kind, level] if baseline is not None else None
            limit = limits.get((kind, level))
            ratio, mark, change = percentages(nim_bytes, zlib_bytes, previous, limit)
            line += f"{ratio + '%':>8}{mark or ' '}"
            if baseline is not None:
                line += f"{change + '%':>11}"
            row.extend((nim_bytes, zlib_bytes, ratio, MARKS[mark], change))
            counts[mark] += 1
        print(line.rstrip())
        rows.append(row)
    pairs = len(results) * len(LEVELS)
    print(f"Of {pairs} kind/level pairs: {counts['*']} missed, {counts['+']} accepted.")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("worker")
    parser.add_argument("file", type=Path, nargs="?", help="save TSV and compare with its old sizes")
    args = parser.parse_args()
    limits = accepted_limits(ACCEPTED)
    baseline = None
    if args.file is not None:
        # The table is written last: find a wrong folder before the long measuring.
        if not args.file.parent.is_dir():
            raise ValueError(f"{args.file}: no such folder")
        try:
            baseline = read_baseline(args.file)
        except FileNotFoundError:
            pass
    scratch = Path(__file__).resolve().parent.parent / ".scratch"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="deflate-sizes-", dir=scratch) as work:
        results = {
            kind: measure(args.worker, Path(work), kind, generate)
            for kind, generate in KINDS.items()
        }
    rows = show_table(results, baseline, limits)
    if args.file is not None:
        with args.file.open("w", encoding="utf-8", newline="") as out:
            writer = csv.writer(out, delimiter="\t", lineterminator="\n")
            writer.writerow(HEADER)
            writer.writerows(rows)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, ZeroDivisionError, subprocess.CalledProcessError) as err:
        sys.exit(f"sizes: {err}")
