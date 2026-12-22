#!/usr/bin/env python3
"""Independent Python stdlib `csv` differential oracle for ExportDrift.

Zero third-party dependencies. Exercises ExportDrift's built CLI against Python's
standard `csv` module across randomized contracts, multilingual aliases, BOMs,
CRLF/LF, multiline quoted fields, escaped quotes, extra-column policies, lossless
reordering idempotence, malformed adversarial inputs, and real-CSV diff soundness.
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import random
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

DELIMS = {"comma": ",", "semicolon": ";", "tab": "\t"}
DELIM_NAMES = ["comma", "semicolon", "tab"]


def run_cli(node: str, cli: str, args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [node, cli, *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=60,
    )


def parse_csv_python(raw_bytes: bytes, delim_char: str, expect_bom: bool) -> list[list[str]]:
    has_bom = raw_bytes.startswith(b"\xef\xbb\xbf")
    assert has_bom == expect_bom, f"BOM mismatch: expected {expect_bom}, got {has_bom}"
    text = (raw_bytes[3:] if has_bom else raw_bytes).decode("utf-8")
    reader = csv.reader(io.StringIO(text, newline=""), delimiter=delim_char, quotechar='"', doublequote=True)
    return list(reader)


def write_csv_python(rows: list[list[str]], delim_char: str, eol: str, bom: bool) -> bytes:
    buf = io.StringIO(newline="")
    writer = csv.writer(
        buf,
        delimiter=delim_char,
        quotechar='"',
        doublequote=True,
        lineterminator=eol,
        quoting=csv.QUOTE_MINIMAL,
    )
    writer.writerows(rows)
    data = buf.getvalue().encode("utf-8")
    return (b"\xef\xbb\xbf" + data) if bom else data


def random_cell(rng: random.Random) -> str:
    choices = [
        "plain",
        "123.45",
        "",
        "中文数据",
        "with,comma",
        "with;semi",
        "with\ttab",
        'quote "inside" text',
        "line1\nline2",
        "crlf\r\ninside",
        "emoji 🧾 é",
        "  padded  ",
    ]
    return rng.choice(choices)


def build_random_case(rng: random.Random, idx: int) -> tuple[dict, list[list[str]], dict[str, str]]:
    in_delim_name = rng.choice(DELIM_NAMES)
    cols = [
        {"name": "id", "aliases": ["交易编号", "order_id"], "required": True},
        {"name": "amount", "aliases": ["金额", "Amount, CNY"], "required": True},
        {"name": "region", "aliases": ["地区"], "required": False},
        {"name": "note", "aliases": ["备注"], "required": False},
    ]
    allow_extra = rng.choice([True, False])
    enforce_order = rng.choice([True, False])
    contract = {
        "version": 1,
        "delimiter": in_delim_name,
        "columns": cols,
        "allow_extra": allow_extra,
        "enforce_order": enforce_order,
    }

    # Build a compatible header using canonical names or aliases.
    chosen: list[tuple[int, str, str]] = []
    for ci, col in enumerate(cols):
        include = col["required"] or rng.choice([True, False])
        if include:
            spellings = [col["name"], *col["aliases"]]
            chosen.append((ci, col["name"], rng.choice(spellings)))

    if not enforce_order:
        rng.shuffle(chosen)

    header: list[str] = [item[2] for item in chosen]
    if allow_extra and rng.choice([True, False]):
        for ex in [f"Extra_{idx}", "币种"][: rng.randint(1, 2)]:
            pos = rng.randint(0, len(header))
            header.insert(pos, ex)

    rows = [header]
    for _ in range(rng.randint(1, 6)):
        rows.append([random_cell(rng) for _ in header])

    defaults = {"region": "CN", "note": f"DEF-{idx}"}
    return contract, rows, defaults


def oracle_normalize(
    contract: dict,
    input_rows: list[list[str]],
    extra_mode: str,
    defaults: dict[str, str],
) -> list[list[str]]:
    owner: dict[str, str] = {}
    for col in contract["columns"]:
        owner[col["name"]] = col["name"]
        for alias in col["aliases"]:
            owner[alias] = col["name"]

    header = input_rows[0]
    mapped_idx: dict[str, int] = {}
    extras: list[tuple[int, str]] = []
    for i, name in enumerate(header):
        if name in owner:
            mapped_idx[owner[name]] = i
        else:
            extras.append((i, name))

    out_header = [col["name"] for col in contract["columns"]]
    if extra_mode == "keep":
        out_header.extend(name for _, name in extras)

    out_rows = [out_header]
    for row in input_rows[1:]:
        out_row = []
        for col in contract["columns"]:
            cname = col["name"]
            if cname in mapped_idx:
                out_row.append(row[mapped_idx[cname]])
            else:
                out_row.append(defaults.get(cname, ""))
        if extra_mode == "keep":
            for i, _ in extras:
                out_row.append(row[i])
        out_rows.append(out_row)
    return out_rows


def oracle_reorder(contract: dict, input_rows: list[list[str]]) -> list[list[str]]:
    owner: dict[str, str] = {}
    for col in contract["columns"]:
        owner[col["name"]] = col["name"]
        for alias in col["aliases"]:
            owner[alias] = col["name"]

    header = input_rows[0]
    mapped_idx: dict[str, int] = {}
    extras: list[tuple[int, str]] = []
    for i, name in enumerate(header):
        if name in owner:
            mapped_idx[owner[name]] = i
        else:
            extras.append((i, name))

    plan: list[tuple[int, str]] = []
    for col in contract["columns"]:
        if col["name"] in mapped_idx:
            plan.append((mapped_idx[col["name"]], col["name"]))
    for i, name in extras:
        plan.append((i, name))

    out_rows = [[name for _, name in plan]]
    for row in input_rows[1:]:
        out_rows.append([row[i] for i, _ in plan])
    return out_rows


def verify_normalize_oracle(node: str, cli: str, work: Path, rng: random.Random, count: int) -> int:
    for i in range(count):
        contract, rows, defaults = build_random_case(rng, i)
        in_delim = DELIMS[contract["delimiter"]]
        out_delim_name = rng.choice(DELIM_NAMES)
        out_delim = DELIMS[out_delim_name]
        extra_mode = rng.choice(["keep", "drop", "reject"])
        eol_name = rng.choice(["lf", "crlf"])
        in_bom = rng.choice([True, False])
        out_bom = rng.choice([True, False])

        c_path = work / f"norm-c-{i}.json"
        in_path = work / f"norm-in-{i}.csv"
        out_path = work / f"norm-out-{i}.csv"
        c_path.write_text(json.dumps(contract, ensure_ascii=False), encoding="utf-8")
        in_bytes = write_csv_python(rows, in_delim, "\r\n" if rng.choice([True, False]) else "\n", in_bom)
        in_path.write_bytes(in_bytes)

        # Verify Python can round-trip its own generated input cleanly.
        parsed_in = parse_csv_python(in_bytes, in_delim, in_bom)
        assert parsed_in == rows, f"case {i}: python self-parse mismatch"

        known_names = {c["name"] for c in contract["columns"]} | {
            a for c in contract["columns"] for a in c["aliases"]
        }
        has_extras = any(h not in known_names for h in rows[0])

        cmd = [
            "normalize",
            str(c_path),
            str(in_path),
            "--out",
            str(out_path),
            "--extra",
            extra_mode,
            "--delimiter",
            out_delim_name,
            "--line-ending",
            eol_name,
            f"--default=region={defaults['region']}",
            f"--default=note={defaults['note']}",
            "--strict",
            "--json",
        ]
        if out_bom:
            cmd.append("--bom")

        res = run_cli(node, cli, cmd)
        if extra_mode == "reject" and has_extras:
            assert res.returncode == 1, f"case {i}: expected reject exit 1, got {res.returncode}: {res.stderr}"
            assert not out_path.exists(), f"case {i}: rejected run must not publish output"
            continue

        assert res.returncode == 0, f"case {i}: normalize failed ({res.returncode}): {res.stderr}\n{res.stdout}"
        stats = json.loads(res.stdout)
        assert stats["data_rows"] == len(rows) - 1, f"case {i}: row count mismatch"

        out_bytes = out_path.read_bytes()
        actual_rows = parse_csv_python(out_bytes, out_delim, out_bom)
        expected_rows = oracle_normalize(contract, rows, extra_mode, defaults)
        assert actual_rows == expected_rows, (
            f"case {i}: cell mismatch vs Python csv oracle\n"
            f"expected={expected_rows}\nactual={actual_rows}"
        )

        # Reverse-check normalized file with strict target contract.
        target_contract = {
            "version": 1,
            "delimiter": out_delim_name,
            "columns": [{"name": c["name"], "aliases": [], "required": True} for c in contract["columns"]],
            "allow_extra": extra_mode == "keep",
            "enforce_order": True,
        }
        tc_path = work / f"norm-tc-{i}.json"
        tc_path.write_text(json.dumps(target_contract, ensure_ascii=False), encoding="utf-8")
        chk = run_cli(node, cli, ["check", str(tc_path), str(out_path), "--strict", "--json"])
        assert chk.returncode == 0, f"case {i}: strict recheck failed: {chk.stdout} {chk.stderr}"
    return count


def verify_reorder_oracle(node: str, cli: str, work: Path, rng: random.Random, count: int) -> int:
    for i in range(count):
        contract, rows, _ = build_random_case(rng, 1000 + i)
        # Positional reorder also fixes pure order drift even when enforce_order=True.
        delim = DELIMS[contract["delimiter"]]
        in_bom = rng.choice([True, False])
        c_path = work / f"reord-c-{i}.json"
        in_path = work / f"reord-in-{i}.csv"
        out1 = work / f"reord-out1-{i}.csv"
        out2 = work / f"reord-out2-{i}.csv"
        c_path.write_text(json.dumps(contract, ensure_ascii=False), encoding="utf-8")
        in_path.write_bytes(write_csv_python(rows, delim, "\n", in_bom))

        r1 = run_cli(node, cli, ["normalize", str(c_path), str(in_path), str(out1)])
        assert r1.returncode == 0, f"reorder case {i} failed: {r1.stderr} {r1.stdout}"
        b1 = out1.read_bytes()
        actual = parse_csv_python(b1, delim, expect_bom=False)
        expected = oracle_reorder(contract, rows)
        assert actual == expected, f"reorder case {i} mismatch vs Python oracle"

        # Idempotence: reordering an already reordered file yields byte-identical output.
        r2 = run_cli(node, cli, ["normalize", str(c_path), str(out1), str(out2)])
        assert r2.returncode == 0, f"reorder idempotence {i} failed: {r2.stderr}"
        assert out2.read_bytes() == b1, f"reorder case {i} not byte-idempotent"
    return count


def verify_adversarial_inputs(node: str, cli: str, work: Path) -> int:
    strict_c = work / "adv-strict.json"
    strict_c.write_text(
        json.dumps(
            {
                "version": 1,
                "delimiter": "comma",
                "columns": [
                    {"name": "id", "aliases": [], "required": True},
                    {"name": "val", "aliases": [], "required": True},
                ],
                "allow_extra": False,
                "enforce_order": True,
            }
        ),
        encoding="utf-8",
    )
    loose_c = work / "adv-loose.json"
    loose_c.write_text(
        json.dumps(
            {
                "version": 1,
                "delimiter": "comma",
                "columns": [{"name": "id", "aliases": [], "required": False}],
                "allow_extra": True,
                "enforce_order": False,
            }
        ),
        encoding="utf-8",
    )
    cases = [
        ("unclosed-quote", strict_c, b'id,val\n1,"unclosed\n', 2),
        ("trailing-text-after-quote", strict_c, b'id,val\n1,"ok"junk\n', 2),
        ("short-row", strict_c, b"id,val\n1,a\n2\n", 2),
        ("wide-row", strict_c, b"id,val\n1,a,extra\n", 2),
        ("nul-byte", strict_c, b"id,val\n1,a\x00b\n", 2),
        ("bad-utf8", strict_c, b"id,val\n1,\xff\xfe\n", 2),
        ("zero-match-blocked", loose_c, b"product,price\napple,10\n", 1),
    ]
    for name, c_path, payload, expected_code in cases:
        inp = work / f"adv-{name}.csv"
        out = work / f"adv-{name}-out.csv"
        inp.write_bytes(payload)
        res = run_cli(node, cli, ["normalize", str(c_path), str(inp), "--out", str(out), "--json"])
        assert res.returncode == expected_code, (
            f"adversarial {name}: expected {expected_code}, got {res.returncode}: {res.stderr}"
        )
        assert not out.exists(), f"adversarial {name}: output must not exist"
    return len(cases)


def verify_diff_real_csv_soundness(node: str, cli: str, work: Path, rng: random.Random, count: int) -> int:
    verified_compatible = 0
    for i in range(count):
        base_cols = [
            {"name": "id", "aliases": ["k1"] if rng.choice([True, False]) else [], "required": rng.choice([True, False])},
            {"name": "amount", "aliases": [], "required": rng.choice([True, False])},
        ]
        old_c = {
            "version": 1,
            "delimiter": "comma",
            "columns": base_cols,
            "allow_extra": rng.choice([True, False]),
            "enforce_order": rng.choice([True, False]),
        }
        new_c = json.loads(json.dumps(old_c))
        mutation = rng.choice(["add_alias", "relax_req", "allow_extra", "relax_order", "add_opt_col", "tighten_req"])
        if mutation == "add_alias":
            new_c["columns"][0]["aliases"].append("k2")
        elif mutation == "relax_req":
            new_c["columns"][0]["required"] = False
        elif mutation == "allow_extra":
            new_c["allow_extra"] = True
        elif mutation == "relax_order":
            new_c["enforce_order"] = False
        elif mutation == "add_opt_col":
            new_c["columns"].append({"name": "note", "aliases": [], "required": False})
        else:
            new_c["columns"][1]["required"] = True

        old_p = work / f"diff-old-{i}.json"
        new_p = work / f"diff-new-{i}.json"
        old_p.write_text(json.dumps(old_c), encoding="utf-8")
        new_p.write_text(json.dumps(new_c), encoding="utf-8")
        d = run_cli(node, cli, ["diff", str(old_p), str(new_p), "--direction", "existing", "--json"])
        assert d.returncode in (0, 1), f"diff case {i} error: {d.stderr}"
        diff_json = json.loads(d.stdout)
        if diff_json["summary"]["overall_impact"] != "Compatible":
            continue
        verified_compatible += 1

        # Cross-verify against multiple real CSV headers accepted by old_c.
        probe_headers = [
            ["id", "amount"],
            ["amount", "id"],
            ["id", "k2", "amount"],
            ["id", "note", "amount"],
            ["id"],
        ]
        for hi, hdr in enumerate(probe_headers):
            csv_p = work / f"diff-csv-{i}-{hi}.csv"
            csv_p.write_bytes(write_csv_python([hdr, ["1"] * len(hdr)], ",", "\n", False))
            old_chk = run_cli(node, cli, ["check", str(old_p), str(csv_p)])
            if old_chk.returncode == 0:
                new_chk = run_cli(node, cli, ["check", str(new_p), str(csv_p)])
                assert new_chk.returncode == 0, (
                    f"SOUNDNESS VIOLATION case {i} ({mutation}) header={hdr}: "
                    f"diff claimed Compatible but old passed and new failed ({new_chk.stdout})"
                )
    assert verified_compatible > 0, "expected at least one Compatible diff pair"
    return verified_compatible


def main() -> None:
    parser = argparse.ArgumentParser(description="Independent Python csv oracle for ExportDrift.")
    parser.add_argument("cli", help="Path to built exportdrift.js CLI")
    parser.add_argument("--node", default="node", help="Node.js executable")
    parser.add_argument("--seed", type=int, default=20261222)
    parser.add_argument("--normalize-cases", type=int, default=40)
    parser.add_argument("--reorder-cases", type=int, default=20)
    parser.add_argument("--diff-cases", type=int, default=25)
    args = parser.parse_args()

    cli_path = str(Path(args.cli).resolve())
    rng = random.Random(args.seed)
    work = Path(tempfile.mkdtemp(prefix="exportdrift-oracle-"))
    try:
        n_norm = verify_normalize_oracle(args.node, cli_path, work, rng, args.normalize_cases)
        n_reord = verify_reorder_oracle(args.node, cli_path, work, rng, args.reorder_cases)
        n_adv = verify_adversarial_inputs(args.node, cli_path, work)
        n_diff = verify_diff_real_csv_soundness(args.node, cli_path, work, rng, args.diff_cases)
        print(
            f"Python stdlib csv oracle passed (seed={args.seed}): "
            f"normalize={n_norm}, reorder+idempotence={n_reord}, "
            f"adversarial={n_adv}, compatible_diff_cross_checks={n_diff}."
        )
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
