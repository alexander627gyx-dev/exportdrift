#!/usr/bin/env python3
"""End-to-end integration example: ExportDrift gate -> SQLite import.

Uses only Python 3 standard library (`csv`, `sqlite3`, `subprocess`, `tempfile`)
to show how ExportDrift blocks drifting CSV exports before they reach a SQLite
table while normalizing renamed/reordered exports into canonical columns.
"""

from __future__ import annotations

import csv
import json
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path


def run_exportdrift(cli: Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["node", str(cli), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=60,
    )


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    cli = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (
        root / "_build/js/debug/build/cmd/exportdrift/exportdrift.js"
    )
    contract = root / "examples/payments-contract.json"
    inputs = [
        root / "examples/payments-baseline.csv",
        root / "examples/payments-renamed.csv",
        root / "examples/payments-broken.csv",
    ]

    staging = Path(tempfile.mkdtemp(prefix="exportdrift-sqlite-"))
    try:
        conn = sqlite3.connect(str(staging / "payments.db"))
        conn.execute(
            """
            CREATE TABLE payments (
                source_file TEXT NOT NULL,
                transaction_id TEXT NOT NULL,
                amount REAL NOT NULL,
                settled_at TEXT NOT NULL,
                note TEXT NOT NULL,
                PRIMARY KEY (source_file, transaction_id)
            )
            """
        )

        imported_files = 0
        blocked_files = 0
        for csv_path in inputs:
            out_csv = staging / f"normalized-{csv_path.name}"
            res = run_exportdrift(
                cli,
                [
                    "normalize",
                    str(contract),
                    str(csv_path),
                    "--out",
                    str(out_csv),
                    "--extra",
                    "drop",
                    "--default=note=UNSPECIFIED",
                    "--strict",
                    "--json",
                ],
            )
            if res.returncode != 0:
                blocked_files += 1
                assert not out_csv.exists(), f"Blocked export must not publish output: {csv_path.name}"
                print(f"BLOCKED {csv_path.name} (exit={res.returncode}): prevented dirty import")
                continue

            stats = json.loads(res.stdout)
            assert stats["output_headers"] == ["transaction_id", "amount", "settled_at", "note"]
            with out_csv.open("r", encoding="utf-8", newline="") as fh:
                reader = csv.DictReader(fh)
                for row in reader:
                    conn.execute(
                        "INSERT INTO payments VALUES (?, ?, ?, ?, ?)",
                        (
                            csv_path.name,
                            row["transaction_id"],
                            float(row["amount"]),
                            row["settled_at"],
                            row["note"],
                        ),
                    )
            imported_files += 1
            print(f"IMPORTED {csv_path.name} ({stats['data_rows']} row(s)) -> SQLite")

        conn.commit()
        count, total_amount = conn.execute("SELECT COUNT(*), SUM(amount) FROM payments").fetchone()
        notes = dict(conn.execute("SELECT source_file, note FROM payments").fetchall())
        conn.close()

        assert imported_files == 2 and blocked_files == 1, (imported_files, blocked_files)
        assert count == 2 and abs(total_amount - 85.0) < 1e-9, (count, total_amount)
        assert notes["payments-baseline.csv"] == "synthetic sample"
        assert notes["payments-renamed.csv"] == "UNSPECIFIED"
        print(
            f"SQLite integration passed: imported={imported_files}, blocked={blocked_files}, "
            f"rows={count}, total_amount={total_amount:.2f}"
        )
    finally:
        shutil.rmtree(staging, ignore_errors=True)


if __name__ == "__main__":
    main()
