///|
test "normalize CLI rewrites real CSV, enforces no-overwrite, isolates errors, and leaves no stage files" {
  let dir = create_batch_dir("exportdrift-norm-e2e-")
  errdefer remove_dir_recursive(dir)
  let raw_csv = "\u{feff}\"Amount, CNY\",交易编号,入账日期,extra_col\r\n" +
    "\"1,000.00\",TX-1,2026-12-01,\"memo\nwith \"\"quotes\"\"\"\r\n" +
    "250.50,TX-2,2026-12-02,\r\n"
  let in_path = write_nested_bytes(dir, "in.csv", @utf8.encode(raw_csv))
  let out_path = node_join_path(dir, "normalized.csv")

  let res = command(
    [
      "normalize", payments, in_path, "--out", out_path, "--extra", "keep", "--delimiter",
      "semicolon", "--default", "note=MISSING", "--json",
    ],
    0,
  )
  let stats : @drift.NormalizeStats = @json.from_json(
    @json.parse(res.stdout, reject_duplicate_keys=true),
  )
  assert_eq(stats.data_rows, 2)
  assert_eq(stats.output_columns, 5)
  assert_eq(stats.output_delimiter, "semicolon")
  assert_eq(count_stage_files(dir), 0)

  // Re-parse the written file to confirm round-trip data integrity.
  let written = read_utf8_file(out_path)
  let reparsed : Array[Array[String]] = []
  @drift.CsvStreamParser::new(Semicolon).feed(written, eof=true, (_, _, f) => {
    reparsed.push(f)
  })
  assert_eq(reparsed.length(), 3)
  assert_eq(reparsed[0], [
    "transaction_id", "amount", "settled_at", "note", "extra_col",
  ])
  assert_eq(reparsed[1], [
    "TX-1", "1,000.00", "2026-12-01", "MISSING", "memo\nwith \"quotes\"",
  ])
  assert_eq(reparsed[2], ["TX-2", "250.50", "2026-12-02", "MISSING", ""])

  // Refuse to overwrite existing output file without touching it.
  let overwrite = command(
    ["normalize", payments, in_path, "--out", out_path],
    2,
  )
  assert_true(overwrite.stderr.contains("already exists"))
  assert_eq(read_utf8_file(out_path), written)
  assert_eq(count_stage_files(dir), 0)

  // Reject extra columns policy exits 1 and creates no output/stage files.
  let reject_out = node_join_path(dir, "rejected.csv")
  let rejected = command(
    ["normalize", payments, in_path, "--out", reject_out, "--extra", "reject"],
    1,
  )
  assert_false(path_exists(reject_out))
  assert_eq(count_stage_files(dir), 0)
  assert_true(rejected.stdout.contains("extra columns rejected"))

  // Row width mismatch fails with exit 2 and leaves no partial output or stage file.
  let bad_width_in = write_nested_bytes(
    dir,
    "bad-width.csv",
    @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\nP2,20\n"),
  )
  let bad_width_out = node_join_path(dir, "bad-width-out.csv")
  let bad_res = command(
    ["normalize", payments, bad_width_in, "--out", bad_width_out],
    2,
  )
  assert_true(bad_res.stderr.contains("row width mismatch at record 3"))
  assert_false(path_exists(bad_width_out))
  assert_eq(count_stage_files(dir), 0)

  // Cancellation aborts safely without publishing output or leaving stage artifacts.
  let cancel_out = node_join_path(dir, "cancelled.csv")
  let cancel_opts = parse_normalize_args(
    [payments, in_path, "--out", cancel_out][:],
  )
  let token = @drift.CancellationToken::new()
  token.cancel()
  assert_eq(run_normalize_with_cancel(cancel_opts, token), 2)
  assert_false(path_exists(cancel_out))
  assert_eq(count_stage_files(dir), 0)

  // Source file remains intact byte-for-byte.
  assert_eq(read_utf8_file(in_path), raw_csv)
  remove_dir_recursive(dir)
}

///|
test "normalize CLI blocks zero-match data loss by default, rejects default masking, and warns on opt-in" {
  let dir = create_batch_dir("exportdrift-norm-zero-")
  errdefer remove_dir_recursive(dir)
  let contract_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":false}],"allow_extra":true,"enforce_order":false}
  let contract_path = write_nested_bytes(
    dir,
    "contract.json",
    @utf8.encode(contract_json),
  )
  let raw_csv = "product,price\napple,10\npear,22\n"
  let in_path = write_nested_bytes(dir, "input.csv", @utf8.encode(raw_csv))
  let out_path = node_join_path(dir, "output.csv")

  // Exact reproduction: default normalize refuses zero-match output (exit 1) and never creates output.csv.
  let blocked = command(
    ["normalize", contract_path, in_path, "--out", out_path, "--json"],
    1,
  )
  assert_false(path_exists(out_path))
  assert_eq(count_stage_files(dir), 0)
  let blocked_json = @json.parse(blocked.stdout, reject_duplicate_keys=true)
  guard blocked_json is Object(obj) else { fail("expected JSON object") }
  assert_eq(obj.get("normalized"), Some(Json::boolean(false)))
  guard obj.get("error") is Some(String(err_msg)) else {
    fail("expected error")
  }
  assert_true(err_msg.contains("zero_matched_columns"))
  assert_true(err_msg.contains("--allow-zero-matches"))

  // Configuring --default must NOT mask zero real matched columns.
  let defaulted = command(
    [
      "normalize", contract_path, in_path, "--out", out_path, "--default", "id=FALLBACK",
    ],
    1,
  )
  assert_false(path_exists(out_path))
  assert_true(defaulted.stdout.contains("zero_matched_columns"))

  // Existing target file stays completely untouched when normalization fails.
  let existing_out = write_nested_bytes(
    dir,
    "existing.csv",
    @utf8.encode("keep-me\n"),
  )
  ignore(
    command(["normalize", contract_path, in_path, "--out", existing_out], 2),
  )
  assert_eq(read_utf8_file(existing_out), "keep-me\n")

  // Explicit --allow-zero-matches permits conversion with explicit data-loss warning.
  let drop_out = node_join_path(dir, "drop-allowed.csv")
  let drop_res = command(
    [
      "normalize", contract_path, in_path, "--out", drop_out, "--allow-zero-matches",
      "--json",
    ],
    0,
  )
  let drop_stats : @drift.NormalizeStats = @json.from_json(
    @json.parse(drop_res.stdout, reject_duplicate_keys=true),
  )
  assert_eq(drop_stats.mapped_columns, 0)
  assert_eq(drop_stats.dropped_extra_columns, 2)
  assert_false(drop_stats.warnings.is_empty())
  assert_true(
    drop_stats.warnings[0].contains("all 2 input column(s) were dropped"),
  )

  // Text mode surfaces WARNING lines when explicit --allow-zero-matches is used.
  let text_out = node_join_path(dir, "text-allowed.csv")
  let text_res = command(
    [
      "normalize", contract_path, in_path, "--out", text_out, "--extra", "keep",
      "--allow-zero-matches",
    ],
    0,
  )
  assert_true(text_res.stdout.contains("WARNING:"))
  assert_true(read_utf8_file(text_out).contains("id,product,price\n"))

  // --extra reject with --allow-zero-matches still rejects undeclared columns (exit 1).
  let reject_out = node_join_path(dir, "reject-zero.csv")
  ignore(
    command(
      [
        "normalize", contract_path, in_path, "--out", reject_out, "--extra", "reject",
        "--allow-zero-matches",
      ],
      1,
    ),
  )
  assert_false(path_exists(reject_out))

  // --min-matched and --min-match-ratio count only real matched columns, not defaults.
  let two_col_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":false},{"name":"note","aliases":[],"required":false}],"allow_extra":true,"enforce_order":false}
  let two_col_contract = write_nested_bytes(
    dir,
    "two-col.json",
    @utf8.encode(two_col_json),
  )
  let partial_in = write_nested_bytes(
    dir,
    "partial.csv",
    @utf8.encode("id,extra\n1,x\n"),
  )
  let min_fail_out = node_join_path(dir, "min-fail.csv")
  let min_fail = command(
    [
      "normalize", two_col_contract, partial_in, "--out", min_fail_out, "--default",
      "note=N/A", "--min-matched", "2",
    ],
    1,
  )
  assert_false(path_exists(min_fail_out))
  assert_true(min_fail.stdout.contains("min_matched_columns"))

  let ratio_fail_out = node_join_path(dir, "ratio-fail.csv")
  let ratio_fail = command(
    [
      "normalize", two_col_contract, partial_in, "--out", ratio_fail_out, "--default",
      "note=N/A", "--min-match-ratio", "0.75",
    ],
    1,
  )
  assert_false(path_exists(ratio_fail_out))
  assert_true(ratio_fail.stdout.contains("min_match_ratio"))

  let min_ok_out = node_join_path(dir, "min-ok.csv")
  ignore(
    command(
      [
        "normalize", two_col_contract, partial_in, "--out", min_ok_out, "--default",
        "note=N/A", "--min-matched", "1", "--min-match-ratio", "0.5",
      ],
      0,
    ),
  )
  assert_eq(read_utf8_file(min_ok_out), "id,note\n1,N/A\n")

  // Source input remains untouched byte-for-byte.
  assert_eq(read_utf8_file(in_path), raw_csv)
  assert_eq(count_stage_files(dir), 0)
  remove_dir_recursive(dir)
}

///|
test "scan isolates malformed files, recurses, and sorts by relative path" {
  let root = create_workspace()
  let valid = "transaction_id,amount,settled_at\n"
  ignore(write_fixture(root, "nested/末尾.CSV", @utf8.encode(valid)))
  ignore(write_fixture(root, "a.csv", b"\"bad"))
  ignore(write_fixture(root, "ignore.csv.txt", b"broken"))
  ignore(write_fixture(root, "b.csv", b"amount\n"))
  ignore(write_fixture(root, "nested/c.csv", b"\xff"))
  let output = invoke_command(["scan", payments, root, "--json"], 2)
  assert_eq(output.stderr, "")
  let scan : ScanOutput = @json.from_json(
    @json.parse(output.stdout, reject_duplicate_keys=true),
  )
  assert_eq(scan.files.map(f => f.path), [
    "a.csv", "b.csv", "nested/c.csv", "nested/末尾.CSV",
  ])
  assert_eq(scan.files.map(f => f.status), [
    "error", "drift", "error", "compatible",
  ])
  assert_true(
    scan.files[0].error is String(message) && message.contains("unclosed quote"),
  )
  assert_true(scan.files[0].report is Null)
  assert_true(
    scan.files[0].error is String(detail) && detail.has_prefix("CSV \"a.csv\":"),
  )
  assert_true(
    scan.files[2].error is String(reason) &&
    reason == "CSV \"nested/c.csv\": invalid UTF-8",
  )
  assert_true(scan.files[1].report is { "compatible": false, .. })
  assert_true(scan.files[3].report is { "compatible": true, .. })
  assert_true(scan.files[3].error is Null)
  let counts = scan.summary
  assert_eq([counts.total, counts.compatible, counts.drift, counts.errors], [
    4, 1, 1, 2,
  ])
  let human = invoke_command(["scan", payments, root], 2)
  assert_true(human.stdout.contains("nested/末尾.CSV"))
  assert_true(human.stderr.contains("invalid UTF-8"))
}

///|
test "failures-only scan filters output without changing totals or exit status" {
  let root = create_workspace()
  let valid = b"transaction_id,amount,settled_at\n"
  ignore(write_fixture(root, "a.csv", valid))
  let args = ["scan", payments, root, "--json", "--failures-only"]
  let clean = command(args, 0)
  assert_true(
    @json.parse(clean.stdout)
    is { "files": [], "summary": { "total": 1, "compatible": 1, .. }, .. },
  )
  ignore(write_fixture(root, "b.csv", b"id"))
  ignore(write_fixture(root, "nested/d.csv", valid))
  let human = command(["scan", payments, root, "--failures-only"], 1)
  assert_false(human.stdout.contains("a.csv"))
  assert_true(human.stdout.contains("b.csv"))
  ignore(write_fixture(root, "nested/c.csv", b"\xff"))
  let partial = invoke_command(
    ["scan", payments, root, "--failures-only", "--json"],
    2,
  )
  let scan : ScanOutput = @json.from_json(@json.parse(partial.stdout))
  assert_eq(scan.files.map(f => f.path), ["b.csv", "nested/c.csv"])
  assert_eq(scan.files.map(f => f.status), ["drift", "error"])
  let s = scan.summary
  assert_eq([s.total, s.compatible, s.drift, s.errors], [4, 2, 1, 1])
}

///|
test "scan recognizes empty directories, pure drift, success and root errors" {
  let root = create_workspace()
  assert_true(command(["scan", payments, root], 0).stdout.contains("Total 0"))
  let path = write_fixture(
    root, "export.csv", b"transaction_id,amount,settled_at",
  )
  assert_true(
    command(["scan", payments, root], 0).stdout.contains("compatible 1"),
  )
  ignore(write_fixture(root, "bad.csv", b"id"))
  assert_true(command(["scan", payments, root], 1).stdout.contains("drift 1"))
  ignore(command(["scan", payments, path, "--json"], 2))
  ignore(command(["scan", path, root, "--json"], 2))
}

///|
test "both normalization modes protect a literal FEFF at the start of the canonical name" {
  let schema = fixture(
    "literal-bom.json",
    (
      #|{"version":1,"delimiter":"comma","columns":[{"name":"\ufeffid","aliases":["key"],"required":true}],"allow_extra":false,"enforce_order":false}
    ),
  )
  let input = fixture("literal-bom.csv", "key\n001\n")
  for mode in ["full", "reorder"] {
    let output = workspace + "/literal-" + mode + ".csv"
    let args = ["normalize", schema, input]
    if mode == "full" {
      args.push("--out")
    }
    args.push(output)
    ignore(command(args, 0))
    let report = check_json(schema, output, 0)
    assert_eq(report.mapping[0].observed, "\u{feff}id")
  }
}

///|
test "normalize publishes one complete file and never replaces an existing path" {
  let source = "examples/payments-renamed.csv"
  let destination = workspace + "/normalized.csv"
  let args = ["normalize", payments, source, destination]
  assert_eq(command(args, 0).stdout, "")
  let expected = "transaction_id,amount,settled_at,Currency\r\npay-001,42.50,2026-12-01,CNY\r\n"
  assert_eq(fixture_contents(destination), Some(expected))
  assert_true(check_json(payments, destination, 0).compatible)
  assert_true(command(args, 2).stderr.contains("already exists"))
  assert_eq(fixture_contents(destination), Some(expected))
  let own = fixture("same.csv", "transaction_id,amount,settled_at")
  ignore(command(["normalize", payments, own, own], 2))
  assert_eq(fixture_contents(own), Some("transaction_id,amount,settled_at"))
  let malformed = fixture(
    "late-invalid.csv", "transaction_id,amount,settled_at\n1,2",
  )
  let conflict = command(["normalize", payments, malformed, destination], 2)
  assert_true(conflict.stderr.contains("already exists"))
  assert_eq(fixture_contents(destination), Some(expected))
}

///|
test "streaming CLI handles split UTF-8 and discards temporary output on late errors" {
  let root = create_workspace()
  let prefix = "amount,transaction_id,settled_at\r\n"
  let padding = "x".repeat(65535 - prefix.length() - 3)
  let row = "1,\"\{padding}🧾\r\nz\",today\r\n"
  let input = write_fixture(
    root,
    "large.csv",
    @utf8.encode(prefix + row + "2,B,today"),
  )
  let destination = root + "/out.csv"
  ignore(command(["normalize", payments, input, destination], 0))
  assert_eq(
    fixture_contents(destination),
    Some(
      "transaction_id,amount,settled_at\r\n\"\{padding}🧾\r\nz\",1,today\r\nB,2,today\r\n",
    ),
  )
  let failed = root + "/failed.csv"
  let bad = write_fixture(root, "late.csv", @utf8.encode(prefix + row + "2,B"))
  assert_true(
    command(["normalize", payments, bad, failed], 2).stderr.contains("record 3"),
  )
  let truncated = write_fixture(
    root,
    "tail.csv",
    @utf8.encode(prefix + row) + b"\xf0\x9f",
  )
  assert_true(
    command(["normalize", payments, truncated, failed], 2).stderr.contains(
      "invalid UTF-8",
    ),
  )
  assert_true(fixture_contents(failed) is None)
  assert_false(has_temp_output(root))
}

///|
test "normalize enforces byte limits before and after expanding aliases" {
  let destination = workspace + "/oversized-output.csv"
  let name = "🧾".repeat(16384) + "x"
  let schema = fixture(
    "long-name.json",
    "{\"version\":1,\"delimiter\":\"comma\",\"allow_extra\":false,\"enforce_order\":true,\"columns\":[{\"name\":\"\{name}\",\"required\":true,\"aliases\":[\"x\"]}]}",
  )
  let small = fixture("tiny.csv", "x\n1")
  let large = fixture("big-header.csv", name)
  let expanded = command(["normalize", schema, small, destination], 2)
  assert_true(expanded.stderr.has_prefix("Output "))
  assert_true(expanded.stderr.contains("65536 bytes"))
  let original = command(["normalize", schema, large, destination], 2)
  assert_true(original.stderr.has_prefix("CSV "))
  assert_true(original.stderr.contains("65536 bytes"))
  let huge = temporary_file(
    "big-body.csv",
    b"transaction_id,amount,settled_at\n" +
    Bytes::make(16 * 1024 * 1024 + 1, 0x31),
  )
  assert_true(
    command(["normalize", payments, huge, destination], 2).stderr.contains(
      "record 2: exceeds 16777216 bytes",
    ),
  )
  assert_true(fixture_contents(destination) is None)
}

///|
test "normalize blocks malformed records and ambiguous headers without creating output" {
  let destination = workspace + "/rejected.csv"
  let broken = "examples/payments-broken.csv"
  assert_true(
    command(["normalize", payments, broken, destination], 1).stdout.contains(
      "ambiguous_column",
    ),
  )
  assert_true(fixture_contents(destination) is None)
  let bad = fixture(
    "bad-row.csv", "transaction_id,amount,settled_at\nA,10,x\nB,11",
  )
  assert_true(
    command(["normalize", payments, bad, destination], 2).stderr.contains(
      "record 3",
    ),
  )
  let bytes = temporary_file(
    "body-encoding.csv", b"transaction_id,amount,settled_at\n\xff",
  )
  ignore(command(["normalize", payments, bytes, destination], 2))
  assert_true(fixture_contents(destination) is None)
}

///|
test "normalize --out enforces record limit and usage documents dual-track semantics" {
  let help = command(["--help"], 0).stdout
  assert_true(help.contains("hard links"))
  assert_true(help.contains("forward-only exits 0"))
  assert_true(help.contains("scan read/parse error"))
  let bad_scan = command(["scan", "-c.json", "examples"], 2)
  assert_true(bad_scan.stderr.contains("Invalid arguments for scan"))
  let destination = workspace + "/out-limit.csv"
  let huge = temporary_file(
    "big-body-out.csv",
    b"transaction_id,amount,settled_at\n" +
    Bytes::make(16 * 1024 * 1024 + 1, 0x31),
  )
  let failed = command(["normalize", payments, huge, "--out", destination], 2)
  assert_true(failed.stderr.contains("exceeds 16777216 bytes"))
  assert_true(fixture_contents(destination) is None)
}

///|
test "scan isolates directory read errors via fault injection and normalize --out covers explicit lf/drop" {
  let dir = create_batch_dir("exportdrift-scan-faults-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "ok.csv",
      @utf8.encode("transaction_id,amount,settled_at\n1,2,3\n"),
    ),
  )
  let locked_sub = create_empty_subdir(dir, "locked")
  ignore(
    write_nested_bytes(
      dir,
      "locked/hidden.csv",
      @utf8.encode("transaction_id,amount,settled_at\n1,2,3\n"),
    ),
  )
  let sub_rules : Json = [
    { "target": Json::string(locked_sub), "op": Json::string("eacces") },
  ]
  let mut sub_out = ""
  let mut sub_status = 0
  with_dir_faults(sub_rules.stringify(), () => {
    let r = capture_in_process(
      () => execute(Json(["scan", payments, dir, "--json"]).stringify()),
      (status, stdout, stderr) => { status, stdout, stderr, },
    )
    sub_status = r.status
    sub_out = r.stdout
  })
  assert_eq(sub_status, 2)
  assert_true(sub_out.contains("\"path\":\"locked\""))
  assert_true(sub_out.contains("\"status\":\"error\""))

  let root_rules : Json = [
    { "target": Json::string(dir), "op": Json::string("eacces") },
  ]
  let mut root_err = ""
  with_dir_faults(root_rules.stringify(), () => {
    let r = try! command_in_process(["scan", payments, dir], 2)
    root_err = r.stderr
  })
  assert_true(root_err.contains("root_read_error"))

  // Explicit --extra drop and --line-ending lf plus huge header batch ReadFailure classification.
  let out_lf = dir + "/explicit-lf.csv"
  ignore(
    command(
      [
        "normalize", payments, "examples/payments-renamed.csv", "--out", out_lf,
        "--extra", "drop", "--line-ending", "lf",
      ],
      0,
    ),
  )
  assert_eq(
    read_utf8_file(out_lf),
    "transaction_id,amount,settled_at,note\npay-001,42.50,2026-12-01,\n",
  )
  ignore(write_nested_bytes(dir, "giant-header.csv", Bytes::make(66000, 0x61)))
  let batch_giant = command(["batch", payments, dir, "--json"], 1)
  assert_true(batch_giant.stdout.contains("CSV header exceeds 65536 bytes"))
}

///|
test "normalize --out checks encoded header bytes including BOM and output delimiter quoting" {
  let root = create_workspace()
  let input = write_fixture(root, "tiny.csv", b"x\n1")
  let name = "a".repeat(65530) + ";"
  let schema = write_fixture(
    root,
    "schema.json",
    @utf8.encode(
      "{\"version\":1,\"delimiter\":\"comma\",\"allow_extra\":false,\"enforce_order\":true,\"columns\":[{\"name\":\"\{name}\",\"required\":true,\"aliases\":[\"x\"]}]}",
    ),
  )
  let exact = root + "/exact.csv"
  let args = [
    "normalize", schema, input, "--bom", "--delimiter", "semicolon", "--out", exact,
  ]
  ignore(command(args, 0))
  assert_eq(fixture_contents(exact), Some("\u{feff}\"\{name}\"\n1\n"))
  let failed = root + "/too-long.csv"
  args[args.length() - 1] = failed
  ignore(
    write_fixture(
      root,
      "schema.json",
      @utf8.encode(
        fixture_contents(schema).unwrap().replace_all(old=";", new="a;"),
      ),
    ),
  )
  let result = command(args, 2)
  assert_true(result.stderr.contains("65536 bytes"))
  assert_true(fixture_contents(failed) is None)
  assert_false(has_temp_output(root))
}

///|
test "malformed default diagnostics do not echo user data" {
  for spec in ["=private-marker", "private-marker", "-private-marker"] {
    let error = command(
      [
        "normalize",
        payments,
        baseline,
        "--out",
        workspace + "/private.csv",
        "--default",
        spec,
      ],
      2,
    )
    assert_true(error.stderr.contains("--default"))
    assert_false(error.stderr.contains("private-marker"))
  }
  let missing = command(
    ["normalize", payments, baseline, "--out", "--default=note=private-marker"],
    2,
  )
  assert_true(missing.stderr.contains("--out"))
  assert_false(missing.stderr.contains("private-marker"))
}

///|
test "zero-match guidance does not suggest a bypass for missing required columns" {
  let input = fixture("wrong-schema.csv", "product,price\nA,10\n")
  let destination = workspace + "/blocked-schema.csv"
  for flag in [[], ["--allow-zero-matches"]] {
    let args = ["normalize", payments, input, "--out", destination, "--json"]
    for arg in flag {
      args.push(arg)
    }
    let result = command(args, 1)
    let payload = @json.parse(result.stdout)
    guard payload is { "normalized": false, "error": String(message), .. } else {
      fail("missing error")
    }
    assert_true(message.contains("missing_required"))
    assert_false(message.contains("--allow-zero-matches"))
    assert_true(fixture_contents(destination) is None)
  }
}

///|
test "long legal CSV names work with both normalize modes" {
  let root = workspace
  for flag in [[], ["--out"]] {
    let output = root + "/" + "b".repeat(225 + flag.length()) + ".csv"
    let args = ["normalize", payments, baseline]
    for arg in flag {
      args.push(arg)
    }
    args.push(output)
    ignore(command(args, 0))
    let saved = fixture_contents(output)
    assert_true(saved is Some(_))
    ignore(command(args, 2))
    assert_eq(fixture_contents(output), saved)
    assert_false(has_temp_output(root))
  }
}
