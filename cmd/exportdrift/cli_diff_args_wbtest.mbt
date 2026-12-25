///|
test "diff CLI classifies compatible, manual-review, and breaking changes with CI exit codes" {
  let old_contract = read_contract(payments).contract()
  let compat_contract : @drift.Contract = {
    ..old_contract,
    columns: [
      {
        name: "payment_id",
        aliases: ["transaction_id", "交易编号", "Payment ID"],
        required: true,
      },
      old_contract.columns[1],
      old_contract.columns[2],
      old_contract.columns[3],
      { name: "currency", aliases: ["币种"], required: false, },
    ],
  }
  let review_contract : @drift.Contract = {
    ..old_contract,
    columns: [
      old_contract.columns[0],
      old_contract.columns[1],
      old_contract.columns[2],
      { name: "notes", aliases: [], required: false, },
    ],
  }
  let breaking_contract : @drift.Contract = {
    ..old_contract,
    delimiter: "semicolon",
    allow_extra: false,
  }

  let compat_path = fixture(
    "diff-compat.json",
    compat_contract.to_json().stringify(),
  )
  let review_path = fixture(
    "diff-review.json",
    review_contract.to_json().stringify(),
  )
  let breaking_path = fixture(
    "diff-breaking.json",
    breaking_contract.to_json().stringify(),
  )

  let ok_res = command(["diff", payments, compat_path, "--json"], 0)
  let ok_diff : @drift.ContractDiff = @json.from_json(
    @json.parse(ok_res.stdout, reject_duplicate_keys=true),
  )
  assert_false(ok_diff.is_breaking())

  // Same evolution is breaking for downstream consumers still on old contract.
  ignore(
    command(["diff", payments, compat_path, "--direction", "downstream"], 1),
  )

  // Manual review passes by default (exit 0) and blocks CI with --fail-on-review (exit 1).
  let review_text = command(["diff", payments, review_path], 0).stdout
  assert_true(review_text.contains("MANUAL REVIEW"))
  assert_true(review_text.contains("rename_candidate"))
  ignore(command(["diff", payments, review_path, "--fail-on-review"], 1))

  // Breaking contract returns exit 1 and writes stable JSON when --out is given.
  let dir = create_batch_dir("exportdrift-diff-out-")
  errdefer remove_dir_recursive(dir)
  let out_path = node_join_path(dir, "diff.json")
  ignore(
    command(["diff", payments, breaking_path, "--json", "--out", out_path], 1),
  )
  assert_true(read_utf8_file(out_path).contains("\"DelimiterChanged\""))
  // Invalid direction returns exit 2.
  ignore(command(["diff", payments, compat_path, "--direction", "sideways"], 2))
  remove_dir_recursive(dir)
}

///|
test "strict mode, min match thresholds, contract typo detection, and delimiter mismatch work consistently across CLI commands" {
  let loose_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号"],"required":false},
    #|   {"name":"amount","aliases":["金额"],"required":false},
    #|   {"name":"settled_at","aliases":["入账日期"],"required":false},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let loose_path = fixture("loose-optional.json", loose_json)
  let unrelated_csv = fixture("unrelated.csv", "foo,bar,baz\n1,2,3\n")
  let wrong_delim_csv = fixture(
    "wrong-delim.csv", "transaction_id;amount;settled_at\nP1;10;2026-12-01\n",
  )
  let partial_csv = fixture(
    "partial.csv", "transaction_id,amount,extra\nP1,10,x\n",
  )
  let suspicious_csv = fixture(
    "suspicious.csv", "transaction_id,amount\u{200b}, settled_at \nP1,10,2026-12-01\n",
  )

  // Lenient check keeps exit 0 on loose contract but emits zero_matched_columns info diagnostic.
  let lenient_out = command(["check", loose_path, unrelated_csv], 0).stdout
  assert_true(lenient_out.contains("INFO [zero_matched_columns]"))

  // Strict check blocks zero-match, delimiter mismatch, and suspicious names with exit 1.
  let strict_zero = command(["check", loose_path, unrelated_csv, "--strict"], 1).stdout
  assert_true(strict_zero.contains("ERROR [zero_matched_columns]"))

  let strict_delim = command(
      ["check", loose_path, wrong_delim_csv, "--strict"],
      1,
    ).stdout
  assert_true(strict_delim.contains("ERROR [suspected_delimiter_mismatch]"))
  assert_true(strict_delim.contains("\"semicolon\""))

  let strict_suspicious = command(
      ["check", loose_path, suspicious_csv, "--strict"],
      1,
    ).stdout
  assert_true(strict_suspicious.contains("ERROR [invisible_char_header]"))
  assert_true(strict_suspicious.contains("ERROR [edge_whitespace_header]"))

  // Threshold options enforce min matched count and ratio cleanly.
  ignore(command(["check", loose_path, partial_csv, "--min-matched", "2"], 0))
  let low_cnt = command(
      ["check", loose_path, partial_csv, "--min-matched", "3"],
      1,
    ).stdout
  assert_true(low_cnt.contains("ERROR [min_matched_columns]"))

  ignore(
    command(["check", loose_path, partial_csv, "--min-match-ratio", "0.5"], 0),
  )
  let low_ratio = command(
      ["check", loose_path, partial_csv, "--min-match-ratio", "0.75"],
      1,
    ).stdout
  assert_true(low_ratio.contains("ERROR [min_match_ratio]"))

  // Contract typos fail even without --strict; unknown metadata fails with --strict / --reject-unknown-fields.
  let typo_path = fixture(
    "typo-contract.json",
    loose_json.replace(
      old="\"allow_extra\":true",
      new="\"allow_extra\":true,\"allow_extras\":false",
    ),
  )
  assert_true(
    invalid_contract(typo_path).contains("did you mean \"allow_extra\""),
  )

  let meta_path = fixture(
    "meta-contract.json",
    loose_json.replace(old="{", new="{\"description\":\"demo\","),
  )
  ignore(command(["check", meta_path, partial_csv], 0))
  let strict_meta = command(["check", meta_path, partial_csv, "--strict"], 2)
  assert_true(
    strict_meta.stderr.contains("unknown contract field \"description\""),
  )

  // Batch & normalize enforce identical --strict protection.
  let dir = create_batch_dir("exportdrift-strict-e2e-")
  errdefer remove_dir_recursive(dir)
  ignore(write_nested_bytes(dir, "bad.csv", @utf8.encode("foo,bar\n1,2\n")))
  ignore(command(["batch", loose_path, dir, "--strict"], 1))
  let blocked_out = node_join_path(dir, "blocked.csv")
  ignore(
    command(
      ["normalize", loose_path, unrelated_csv, "--out", blocked_out, "--strict"],
      1,
    ),
  )
  assert_false(path_exists(blocked_out))
  remove_dir_recursive(dir)
}

///|
test "diff CLI blocks allow_extra alias ambiguity under --fail-on-review and passes provably safe diffs" {
  let old_loose_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":true}],"allow_extra":true,"enforce_order":false}
  let new_loose_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":["order_id"],"required":true}],"allow_extra":true,"enforce_order":false}
  let old_loose = fixture("diff-repro-old.json", old_loose_json)
  let new_loose = fixture("diff-repro-new.json", new_loose_json)
  let csv = fixture("diff-repro.csv", "id,order_id\n1,2\n")

  // Cross-check real CSV against old (pass) and new (fail with ambiguous_column).
  ignore(command(["check", old_loose, csv], 0))
  let bad_check = command(["check", new_loose, csv], 1)
  assert_true(bad_check.stdout.contains("ambiguous_column"))

  // Diff must classify as ManualReview (NOT Compatible), and --fail-on-review must exit 1.
  let diff_json_out = command(["diff", old_loose, new_loose, "--json"], 0).stdout
  let diff_val : @drift.ContractDiff = @json.from_json(
    @json.parse(diff_json_out, reject_duplicate_keys=true),
  )
  assert_eq(diff_val.summary.overall_impact, ManualReview)
  assert_true(diff_val.needs_review())
  ignore(command(["diff", old_loose, new_loose, "--fail-on-review"], 1))
  ignore(
    command(["diff", old_loose, new_loose, "--direction", "downstream"], 1),
  )

  // When allow_extra=false, adding an alias is provably Compatible even with --fail-on-review.
  let old_closed_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":true}],"allow_extra":false,"enforce_order":false}
  let new_closed_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":["order_id"],"required":true}],"allow_extra":false,"enforce_order":false}
  let old_closed = fixture("diff-closed-old.json", old_closed_json)
  let new_closed = fixture("diff-closed-new.json", new_closed_json)
  let closed_out = command(
      ["diff", old_closed, new_closed, "--fail-on-review", "--json"],
      0,
    ).stdout
  let closed_diff : @drift.ContractDiff = @json.from_json(
    @json.parse(closed_out, reject_duplicate_keys=true),
  )
  assert_eq(closed_diff.summary.overall_impact, Compatible)
}

///|
test "CLI validates missing values, flag swallowing, duplicates, conflicts, and hyphenated values across all 5 subcommands" {
  let dir = create_batch_dir("exportdrift-cli-args-")
  errdefer remove_dir_recursive(dir)
  let ok_csv = write_nested_bytes(
    dir,
    "ok.csv",
    @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
  )
  let hyphen_csv = write_nested_bytes(
    dir,
    "-hyphen.csv",
    @utf8.encode("transaction_id,amount,settled_at\nP2,20,2026-12-01\n"),
  )
  let never_out = node_join_path(dir, "must-not-exist.csv")

  // 1. Exact reproduction: --name missing value must NOT swallow --strict!
  let swallowed = command(
    ["batch", payments, dir, "--name", "--strict", "--json"],
    2,
  )
  assert_true(swallowed.stderr.contains("missing value for --name"))
  assert_true(swallowed.stderr.contains("--strict"))

  // 2. Missing/empty/swallowed values across all subcommands.
  ignore(command(["check", payments, ok_csv, "--min-matched", "--json"], 2))
  ignore(command(["check", payments, ok_csv, "--min-matched", ""], 2))
  ignore(command(["check", payments, ok_csv, "--min-match-ratio", "-0.5"], 2))
  ignore(command(["batch", payments, dir, "--out", "--json"], 2))
  ignore(command(["batch", payments, dir, "--ext", ""], 2))
  ignore(command(["diff", payments, payments, "--direction", "--json"], 2))
  ignore(command(["diff", payments, payments, "--out", ""], 2))
  ignore(command(["normalize", payments, ok_csv, "--out", "--json"], 2))
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--extra", "--strict"],
      2,
    ),
  )
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--default", "=val"],
      2,
    ),
  )
  // No output file may ever be created when argument parsing fails.
  assert_false(path_exists(never_out))

  // 3. Duplicate non-repeatable options and inline values on boolean flags.
  ignore(command(["check", payments, ok_csv, "--strict", "--strict"], 2))
  ignore(command(["check", payments, ok_csv, "--json=true"], 2))
  ignore(
    command(["batch", payments, dir, "--fail-on-empty", "--fail-on-empty"], 2),
  )
  ignore(
    command(
      [
        "diff", payments, payments, "--direction", "existing", "--direction", "downstream",
      ],
      2,
    ),
  )
  ignore(
    command(
      [
        "normalize", payments, ok_csv, "--out", never_out, "--default", "note=a",
        "--default", "note=b",
      ],
      2,
    ),
  )
  assert_false(path_exists(never_out))

  // 4. Mutually exclusive options conflict cleanly with exit 2.
  let conflict_zero = command(
    ["check", payments, ok_csv, "--no-zero-matches", "--allow-zero-matches"],
    2,
  )
  assert_true(conflict_zero.stderr.contains("conflicting options"))

  let conflict_retry = command(
    ["batch", payments, dir, "--retry-from", "report.json", "--name", "*.csv"],
    2,
  )
  assert_true(conflict_retry.stderr.contains("conflicting options"))

  // 5. Snapshot rejects unknown flags and empty paths, supports `--` for hyphenated filenames.
  ignore(command(["snapshot", "--json", ok_csv], 2))
  ignore(command(["snapshot", ""], 2))
  let snap_hyphen = command(["snapshot", "--", hyphen_csv], 0)
  assert_true(snap_hyphen.stdout.contains("\"transaction_id\""))

  // 6. `--opt=value` handles hyphen-prefixed patterns cleanly and repeatable filters still work.
  let hyphen_batch = command(
    ["batch", payments, dir, "--name=-*.csv", "--ext", ".csv", "--json"],
    0,
  )
  assert_true(hyphen_batch.stdout.contains("-hyphen.csv"))
  assert_true(hyphen_batch.stdout.contains("\"compatible\": 1"))

  // 7. `--` handles hyphen-prefixed positional filenames in check & normalize.
  ignore(command(["check", "--strict", "--", payments, hyphen_csv], 0))
  let norm_out = node_join_path(dir, "norm-ok.csv")
  ignore(
    command(
      [
        "normalize",
        "--out=" + norm_out,
        "--default=note=-N/A",
        "--",
        payments,
        hyphen_csv,
      ],
      0,
    ),
  )
  assert_true(read_utf8_file(norm_out).contains(",-N/A\n"))

  // 8. Additional option validation edges: numeric overflow, invalid enums, missing --out,
  //    empty positional paths, CRLF+BOM normalize, --ext *, --exclude-name, and --progress.
  ignore(
    command(["check", payments, ok_csv, "--min-matched", "999999999999"], 2),
  )
  ignore(command(["check", payments, ok_csv, "--min-matched", "abc"], 2))
  ignore(command(["check", payments, ok_csv, "--min-match-ratio", "abc"], 2))
  ignore(command(["check", payments, ok_csv, "--min-match-ratio", "1.5"], 2))
  ignore(command(["check", "", ok_csv], 2))
  ignore(command(["batch", "", dir], 2))
  ignore(command(["diff", "", payments], 2))
  ignore(command(["diff", payments, payments, "--unknown"], 2))
  ignore(command(["normalize", payments, ok_csv], 2))
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--line-ending", "cr"],
      2,
    ),
  )
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--extra", "merge"],
      2,
    ),
  )
  ignore(
    command(
      [
        "normalize", payments, ok_csv, "--out", never_out, "--default", "noequals",
      ],
      2,
    ),
  )
  ignore(command(["snapshot", ok_csv, "comma", "extra"], 2))
  assert_false(path_exists(never_out))

  // Valid --ext *, --exclude-name, --line-ending crlf --bom, and --progress paths.
  let crlf_out = node_join_path(dir, "crlf-bom.csv")
  ignore(
    command(
      [
        "normalize", payments, ok_csv, "--out", crlf_out, "--line-ending", "crlf",
        "--bom",
      ],
      0,
    ),
  )
  assert_true(read_utf8_file(crlf_out).has_prefix("\u{feff}transaction_id"))
  let all_ext = command(
    [
      "batch", payments, dir, "--ext", "*", "--exclude-name", "norm-*", "--exclude-name",
      "crlf-*", "--json",
    ],
    0,
  )
  assert_true(all_ext.stdout.contains("\"compatible\": 2"))
  let prog_argv = ToJson::to_json([
    "batch", payments, dir, "--name", "ok.csv", "--progress",
  ]).stringify()
  let prog_out = capture_in_process(() => execute(prog_argv), (
    status,
    stdout,
    stderr,
  ) => { status, stdout, stderr, })
  assert_eq(prog_out.status, 0)
  assert_true(prog_out.stderr.contains("[1/1] compatible ok.csv"))

  remove_dir_recursive(dir)
}

///|
test "option tokens cannot substitute for missing input or output paths" {
  for
    args in [
      ["snapshot", "--help"],
      ["check", payments, "--json"],
      ["scan", payments, "--failures-only"],
      ["diff", payments, "--json"],
      ["normalize", "missing.json", baseline, "--json"],
      ["normalize", "missing.json", baseline, "-h"],
      ["normalize", "missing.json", baseline, ""],
    ] {
    ignore(command(args, 2))
  }
  let named = fixture("--json", "transaction_id,amount,settled_at")
  assert_true(check_json(payments, named, 0).compatible)
}

///|
test "diff reports both directions but exits for backward incompatibility" {
  for flag in ["--fail-on-review", "--both"] {
    ignore(command(["diff", payments, payments, "--both", flag], 2))
  }
  ignore(
    command(
      ["diff", payments, payments, "--direction", "existing", "--both"],
      2,
    ),
  )
  let strict = fixture("strict.json", snapshot(baseline).to_json().stringify())
  let forward = command(["diff", strict, payments, "--both", "--json"], 0)
  let json = @json.parse(forward.stdout)
  assert_true(
    json is { "backward_compatible": true, "forward_compatible": false, .. },
  )
  let reverse = command(["diff", payments, strict, "--both"], 1)
  assert_true(reverse.stdout.contains("alias_removed"))
  assert_true(reverse.stdout.contains("Backward compatible: false"))
  let identical = command(["diff", payments, payments, "--both", "--json"], 0)
  assert_true(@json.parse(identical.stdout) is { "changes": [], .. })
  let invalid = fixture("v2.json", "{\"version\":2}")
  let error = command(["diff", payments, invalid, "--json"], 2)
  assert_true(error.stderr.contains("only contract version 1 is supported"))
}

///|
test "diff --both text formatting covers breaks-both, breaks-forward, column shifts, --out, and CLI edge flags" {
  let dir = create_batch_dir("exportdrift-diff-both-text-")
  errdefer remove_dir_recursive(dir)
  let old_c = write_nested_bytes(
    dir,
    "old.json",
    @utf8.encode(
      "{\"version\":1,\"delimiter\":\"comma\",\"allow_extra\":false,\"enforce_order\":true,\"columns\":[{\"name\":\"a\",\"aliases\":[],\"required\":true},{\"name\":\"b\",\"aliases\":[],\"required\":true}]}",
    ),
  )
  let new_c = write_nested_bytes(
    dir,
    "new.json",
    @utf8.encode(
      "{\"version\":1,\"delimiter\":\"semicolon\",\"allow_extra\":false,\"enforce_order\":true,\"columns\":[{\"name\":\"b\",\"aliases\":[\"b2\"],\"required\":true},{\"name\":\"a\",\"aliases\":[],\"required\":true},{\"name\":\"c\",\"aliases\":[],\"required\":false}]}",
    ),
  )
  let report_out = dir + "/both.txt"
  let both_res = command(
    ["diff", old_c, new_c, "--both", "--out", report_out],
    1,
  )
  assert_eq(both_res.stdout, "")
  let rendered = read_utf8_file(report_out)
  assert_true(rendered.contains("[breaks both] delimiter"))
  assert_true(rendered.contains("[breaks forward] alias_added"))
  assert_true(rendered.contains("column 2 -> 1"))
  assert_true(rendered.contains("column 3"))
  // Verify `--` end-of-options on diff & batch, `--reject-unknown-fields`, and unknown options.
  ignore(command(["diff", "--", payments, payments], 0))
  ignore(
    command(
      ["batch", "--exclude-name", "*broken*", "--", payments, "examples"],
      0,
    ),
  )
  ignore(command(["check", payments, baseline, "--reject-unknown-fields"], 0))
  ignore(command(["check", payments, baseline, "--unknown-flag"], 2))
  ignore(command(["batch", payments, "examples", "--unknown-flag"], 2))
  ignore(command(["check", payments, baseline, "--min-matched", "abc"], 2))
  ignore(command(["check", payments, baseline, "--min-matched="], 2))
  ignore(command(["check", payments, baseline, "--min-matched"], 2))
}

///|
test "CLI ratio rejects rounded out-of-bounds values and underflow before output" {
  let partial = "examples/payments-renamed.csv"
  let output = workspace + "/invalid-threshold.csv"
  for
    raw in [
      "1.0000000000000001", "10000000000000001e-16", "1e-9999", "-1e-9999",
    ] {
    let option = "--min-match-ratio=" + raw
    let invalid = command(
      ["normalize", payments, baseline, "--out", output, option],
      2,
    )
    assert_true(invalid.stderr.contains("--min-match-ratio"))
    assert_true(fixture_contents(output) is None)
  }
  for raw in ["0", "0e999", "75e-2", "0.750"] {
    ignore(command(["check", payments, partial, "--min-match-ratio=" + raw], 0))
  }
  for raw in ["0.7500000000001", "0.99999999999999999", "10e-1"] {
    ignore(command(["check", payments, partial, "--min-match-ratio=" + raw], 1))
  }
}

///|
test "diff renders multiline names on one line while JSON retains original values" {
  let raw = "multi\nline\u{1b}[31m\r\t\u{202e}尾"
  let before = @drift.snapshot_header(["id"], Comma)
  let after = @drift.snapshot_header(["id", raw], Comma)
  let a = fixture("line-old.json", before.to_json().stringify())
  let b = fixture("line-new.json", after.to_json().stringify())
  let text = command(["diff", a, b], 1).stdout
  assert_false(text.contains("multi\nline"))
  assert_false(text.contains("\u{1b}"))
  assert_true(text.contains("multi\\nline\\u001b[31m\\r\\t\\u202e尾"))
  let report : @drift.ContractDiff = @json.from_json(
    @json.parse(command(["diff", a, b, "--json"], 1).stdout),
  )
  assert_eq(report.changes[0].fields, [raw])
  assert_eq(report.format_text() + "\n", text)
}

///|
test "long legal report names do not overflow the staging filename" {
  let root = workspace
  let output = root + "/" + "a".repeat(225) + ".json"
  let args = ["diff", payments, payments, "--json", "--out", output]
  ignore(command(args, 0))
  let saved = fixture_contents(output)
  assert_true(saved is Some(_))
  ignore(command(args, 2))
  assert_eq(fixture_contents(output), saved)
  assert_false(has_temp_output(root))
}
