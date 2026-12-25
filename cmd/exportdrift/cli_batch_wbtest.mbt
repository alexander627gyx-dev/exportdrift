///|
test "batch CLI inspects nested directories, isolates errors, filters, and retries failed files" {
  let dir = create_batch_dir("exportdrift-batch-e2e-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/ok-baseline.csv",
      @utf8.encode(
        "transaction_id,amount,settled_at,note\nP1,10,2026-12-01,ok\n",
      ),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/ok-renamed.csv",
      @utf8.encode(
        "金额,交易编号,入账日期,extra\n10,P1,2026-12-01,x\n",
      ),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/broken-drift.csv",
      @utf8.encode("transaction_id,settled_at\nP1,2026-12-01\n"),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/broken-quote.csv",
      @utf8.encode("\"transaction_id,amount\n"),
    ),
  )
  ignore(
    write_nested_bytes(dir, "2026/12/broken-utf8.csv", b"\xff\xfe,amount\n"),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/archive/old-bad.csv",
      @utf8.encode("bad_only\n"),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/notes.txt",
      @utf8.encode("ignored text file\n"),
    ),
  )

  let report_file = node_join_path(dir, "batch-report.json")
  // Full scan excluding archive writes atomic report and returns exit code 1.
  let first = command(
    [
      "batch", payments, dir, "--exclude-path", "**/archive/**", "--json", "--out",
      report_file,
    ],
    1,
  )
  assert_eq(first.stdout, "")
  assert_true(path_exists(report_file))

  // Refuses to overwrite an existing --out target.
  let overwrite = command(
    [
      "batch", payments, dir, "--exclude-path", "**/archive/**", "--json", "--out",
      report_file,
    ],
    2,
  )
  assert_true(overwrite.stderr.contains("already exists"))

  let saved_json = read_utf8_file(report_file)
  let failed = @drift.extract_failed_paths(saved_json)
  assert_eq(failed, [
    "2026/12/broken-drift.csv", "2026/12/broken-quote.csv", "2026/12/broken-utf8.csv",
  ])

  // Filter to only ok-* files -> exit code 0 and text report passes.
  let only_ok = command(
    ["batch", payments, dir, "--name", "ok-*", "--path", "2026/12/*"],
    0,
  )
  assert_true(only_ok.stdout.contains("Batch inspection PASSED"))
  assert_true(only_ok.stdout.contains("compatible=2"))

  // Repair all 3 failed files and retry solely from the saved JSON report.
  for rel in failed {
    ignore(
      write_nested_bytes(
        dir,
        rel,
        @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
      ),
    )
  }
  let retried = command(
    ["batch", payments, dir, "--retry-from", report_file, "--json"],
    0,
  )
  assert_true(retried.stdout.contains("\"compatible\": 3"))
  assert_true(retried.stdout.contains("\"complete\": true"))
  assert_true(retried.stdout.contains("\"cancelled\": false"))
  remove_dir_recursive(dir)
}

///|
test "batch CLI cancellation returns exit code 2 and never publishes partial output" {
  let dir = create_batch_dir("exportdrift-batch-cancel-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "a.csv",
      @utf8.encode("transaction_id,amount,settled_at\n"),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "b.csv",
      @utf8.encode("transaction_id,amount,settled_at\n"),
    ),
  )
  let out_file = node_join_path(dir, "never-created.json")
  let opts = parse_batch_args([payments, dir, "--json", "--out", out_file][:])
  let token = @drift.CancellationToken::new()
  token.cancel()
  let status = run_batch_with_cancel(opts, token)
  assert_eq(status, 2)
  assert_false(path_exists(out_file))
  remove_dir_recursive(dir)
}

///|
test "batch CLI scales cleanly across 250 real nested files with mixed faults" {
  let dir = create_batch_dir("exportdrift-batch-scale-")
  errdefer remove_dir_recursive(dir)
  for i = 0; i < 245; i = i + 1 {
    let bucket = i % 5
    let rel = "shard-\{bucket}/export-\{i.to_string().pad_start(3, '0')}.csv"
    let content = if i % 2 == 0 {
      "transaction_id,amount,settled_at\nP\{i},10,2026-12-01\n"
    } else {
      "交易编号,金额,入账日期\nP\{i},20,2026-12-01\n"
    }
    ignore(write_nested_bytes(dir, rel, @utf8.encode(content)))
  }
  for j = 0; j < 5; j = j + 1 {
    let rel = "faults/fault-\{j}.csv"
    let payload = match j {
      0 => @utf8.encode("transaction_id\n")
      1 => @utf8.encode("\"unclosed,amount\n")
      2 => b"\xff\xfe\n"
      3 => @utf8.encode("\r\n")
      _ => @utf8.encode("transaction_id,交易编号,amount,settled_at\n")
    }
    ignore(write_nested_bytes(dir, rel, payload))
  }
  let out = command(["batch", payments, dir, "--json"], 1)
  let parsed = @json.parse(out.stdout, reject_duplicate_keys=true)
  guard parsed is Object(root) else { fail("expected object") }
  guard root.get("summary") is Some(summary_json) else {
    fail("expected summary")
  }
  let summary : @drift.BatchSummary = @json.from_json(summary_json)
  assert_eq(summary.total_discovered, 250)
  assert_eq(summary.total_selected, 250)
  assert_eq(summary.processed, 250)
  assert_eq(summary.compatible, 245)
  assert_eq(summary.incompatible, 2)
  assert_eq(summary.parse_errors, 2)
  assert_eq(summary.read_errors, 1)
  assert_true(summary.complete)
  assert_false(summary.cancelled)
  remove_dir_recursive(dir)
}

///|
test "batch CLI isolates directory scan failures across all 9 real failure scenarios and recovers via retry" {
  let dir = create_batch_dir("exportdrift-dir-faults-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "ok/valid.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
    ),
  )
  let single_bad = node_join_path(dir, "restricted")
  ignore(
    write_nested_bytes(
      dir,
      "restricted/hidden-bad.csv",
      @utf8.encode("only_wrong_col\n1\n"),
    ),
  )
  let nested_bad = node_join_path(dir, "deep/level1/locked")
  ignore(
    write_nested_bytes(
      dir,
      "deep/level1/locked/nested-bad.csv",
      @utf8.encode("only_wrong_col\n2\n"),
    ),
  )
  let vanish_dir = node_join_path(dir, "vanishing")
  ignore(
    write_nested_bytes(
      dir,
      "vanishing/temp.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP2,20,2026-12-01\n"),
    ),
  )

  let parse_summary = fn(
    stdout_text : String,
  ) -> (@drift.BatchSummary, Array[@drift.ScanError]) raise {
    let parsed = @json.parse(stdout_text, reject_duplicate_keys=true)
    guard parsed is Object(root) else { fail("expected JSON object") }
    guard root.get("summary") is Some(sj) else { fail("missing summary") }
    guard root.get("scan_errors") is Some(sej) else {
      fail("missing scan_errors")
    }
    (@json.from_json(sj), @json.from_json(sej))
  }

  // Scenario 1: Unreadable root directory -> exit 1, complete=false, scan_complete=false, root_read_error.
  let root_rules = ToJson::to_json([
    { "target": Json::string(dir), "op": Json::string("eacces") },
  ]).stringify()
  let mut s1_out = ""
  with_dir_faults(root_rules, () => {
    s1_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s1, e1) = parse_summary(s1_out)
  assert_eq(s1.scan_errors, 1)
  assert_false(s1.scan_complete)
  assert_false(s1.complete)
  assert_true(s1.finished)
  assert_eq(s1.empty_reason, Some("scan_failed"))
  assert_eq(e1[0].path, ".")
  assert_eq(e1[0].kind, "root_read_error")
  assert_false(s1_out.contains(dir))

  // Scenario 2 & 6: Single unreadable subdir mixed with valid files (and filter must NOT hide scan error!).
  let single_rules = ToJson::to_json([
    { "target": Json::string(single_bad), "op": Json::string("eacces") },
  ]).stringify()
  let report_file = node_join_path(dir, "scan-fail-report.json")
  let mut s2_text = ""
  with_dir_faults(single_rules, () => {
    ignore(
      try! command_in_process(
        [
          "batch", payments, dir, "--name", "valid*", "--json", "--out", report_file,
        ],
        1,
      ),
    )
    s2_text = try! command_in_process(
        ["batch", payments, dir, "--name", "valid*"],
        1,
      ).stdout
  })
  let s2_json = read_utf8_file(report_file)
  let (s2, e2) = parse_summary(s2_json)
  assert_eq(s2.compatible, 1)
  assert_eq(s2.scan_errors, 1)
  assert_false(s2.scan_complete)
  assert_false(s2.complete)
  assert_eq(e2[0].path, "restricted")
  assert_eq(e2[0].kind, "directory_read_error")
  assert_true(s2_text.contains("INCOMPLETE (directory scan errors)"))
  assert_true(s2_text.contains("[DirectoryScanError]"))
  assert_true(s2_text.contains("restricted"))

  // Scenario 3: Multi-level nested unreadable directory.
  let nested_rules = ToJson::to_json([
    { "target": Json::string(nested_bad), "op": Json::string("eacces") },
  ]).stringify()
  let mut s3_out = ""
  with_dir_faults(nested_rules, () => {
    s3_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s3, e3) = parse_summary(s3_out)
  assert_eq(s3.scan_errors, 1)
  assert_false(s3.complete)
  assert_eq(e3[0].path, "deep/level1/locked")
  assert_eq(e3[0].kind, "directory_read_error")

  // Scenario 4: Multiple unreadable directories simultaneously -> sibling ok/ still checked.
  let multi_rules = ToJson::to_json([
    { "target": Json::string(single_bad), "op": Json::string("eacces") },
    { "target": Json::string(nested_bad), "op": Json::string("eacces") },
  ]).stringify()
  let mut s4_out = ""
  with_dir_faults(multi_rules, () => {
    s4_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s4, e4) = parse_summary(s4_out)
  assert_eq(s4.scan_errors, 2)
  assert_true(s4.compatible >= 1)
  assert_false(s4.complete)
  assert_eq(e4.map(fn(x) { x.path }), ["deep/level1/locked", "restricted"])

  // Scenario 5: Directory deleted mid-scan -> recorded as directory_missing, exit 1.
  let vanish_rules = ToJson::to_json([
    {
      "target": Json::string(vanish_dir),
      "op": Json::string("delete_on_enter"),
    },
  ]).stringify()
  let mut s5_out = ""
  with_dir_faults(vanish_rules, () => {
    s5_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s5, e5) = parse_summary(s5_out)
  assert_eq(s5.scan_errors, 1)
  assert_false(s5.complete)
  assert_eq(e5[0].path, "vanishing")
  assert_eq(e5[0].kind, "directory_missing")

  // Scenario 7 & 9: All directories unreadable vs genuinely empty directory.
  let all_fail_dir = create_batch_dir("exportdrift-all-unreadable-")
  errdefer remove_dir_recursive(all_fail_dir)
  let sub_a = create_empty_subdir(all_fail_dir, "a")
  let sub_b = create_empty_subdir(all_fail_dir, "b")
  let all_fail_rules = ToJson::to_json([
    { "target": Json::string(sub_a), "op": Json::string("eacces") },
    { "target": Json::string(sub_b), "op": Json::string("eacces") },
  ]).stringify()
  let mut s7_out = ""
  with_dir_faults(all_fail_rules, () => {
    s7_out = try! command_in_process(
        ["batch", payments, all_fail_dir, "--json"],
        1,
      ).stdout
  })
  let (s7, _) = parse_summary(s7_out)
  assert_eq(s7.scan_errors, 2)
  assert_eq(s7.total_selected, 0)
  assert_false(s7.complete)
  assert_eq(s7.empty_reason, Some("scan_failed"))

  // Scenario 9: Genuinely empty directory (lenient -> exit 0, complete=true, empty_directory; strict -> exit 1, empty_failed=true).
  let empty_dir = create_batch_dir("exportdrift-truly-empty-")
  errdefer remove_dir_recursive(empty_dir)
  let empty_lenient = command(["batch", payments, empty_dir, "--json"], 0).stdout
  let (s9_l, _) = parse_summary(empty_lenient)
  assert_true(s9_l.complete)
  assert_true(s9_l.scan_complete)
  assert_eq(s9_l.scan_errors, 0)
  assert_false(s9_l.empty_failed)
  assert_eq(s9_l.empty_reason, Some("empty_directory"))

  // Scenario 8: Directory recovers -> retry rescans failed directory, catches hidden-bad.csv, then passes after repair.
  let retry_report_2 = node_join_path(dir, "retry-after-recovery.json")
  let recovery_fail_report = node_join_path(dir, "restricted-fail-report.json")
  // Create a report where restricted/ failed without --name filter so hidden-bad.csv is in scope.
  with_dir_faults(single_rules, () => {
    ignore(
      try! command_in_process(
        [
          "batch", payments, dir, "--exclude-path", "deep/**", "--json", "--out",
          recovery_fail_report,
        ],
        1,
      ),
    )
  })
  // Now restricted/ is readable again -> --retry-from rescans restricted/ and catches hidden-bad.csv (exit 1).
  ignore(
    command(
      [
        "batch", payments, dir, "--retry-from", recovery_fail_report, "--json", "--out",
        retry_report_2,
      ],
      1,
    ),
  )
  let (s8_fail, e8_fail) = parse_summary(read_utf8_file(retry_report_2))
  assert_eq(s8_fail.scan_errors, 0)
  assert_true(s8_fail.scan_complete)
  assert_eq(s8_fail.incompatible, 1)
  assert_true(e8_fail.is_empty())

  // Repair restricted/hidden-bad.csv and retry from retry_report_2 -> exit 0, clearly marked subset retry.
  ignore(
    write_nested_bytes(
      dir,
      "restricted/hidden-bad.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP9,99,2026-12-01\n"),
    ),
  )
  let s8_pass = command(
      ["batch", payments, dir, "--retry-from", retry_report_2],
      0,
    ).stdout
  assert_true(s8_pass.contains("Batch retry PASSED (failed subset only"))

  remove_dir_recursive(empty_dir)
  remove_dir_recursive(all_fail_dir)
  remove_dir_recursive(dir)
}

///|
test "batch CLI enforces empty-task protection and retry report integrity, binding, and privacy" {
  let dir = create_batch_dir("exportdrift-empty-retry-")
  errdefer remove_dir_recursive(dir)
  ignore(write_nested_bytes(dir, "readme.txt", @utf8.encode("not a csv\n")))

  // 1. no_matching_files: lenient passes with reason; --fail-on-empty and --strict exit 1.
  let no_ext_lenient = command(["batch", payments, dir, "--json"], 0).stdout
  assert_true(
    no_ext_lenient.contains("\"empty_reason\": \"no_matching_files\""),
  )
  let no_ext_fail = command(
      ["batch", payments, dir, "--fail-on-empty", "--json"],
      1,
    ).stdout
  assert_true(no_ext_fail.contains("\"empty_failed\": true"))
  ignore(command(["batch", payments, dir, "--strict"], 1))

  // 2. all_filtered_out: CSV exists, filter excludes all -> --fail-on-empty and --strict exit 1.
  ignore(
    write_nested_bytes(
      dir,
      "ok.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
    ),
  )
  let filtered_out = command(
      ["batch", payments, dir, "--name", "nope-*", "--strict", "--json"],
      1,
    ).stdout
  assert_true(filtered_out.contains("\"empty_reason\": \"all_filtered_out\""))
  assert_true(filtered_out.contains("\"empty_failed\": true"))

  // 3. Generate a genuine v2 failed report and verify privacy (no absolute host dir path).
  ignore(write_nested_bytes(dir, "bad.csv", @utf8.encode("wrong_col\n1\n")))
  let good_report_path = node_join_path(dir, "v2-failed.json")
  ignore(
    command(["batch", payments, dir, "--json", "--out", good_report_path], 1),
  )
  let good_report_json = read_utf8_file(good_report_path)
  assert_false(good_report_json.contains(dir))
  assert_true(good_report_json.contains("\"report_version\": 2"))

  // 4. Reject contract change during retry (exit 2).
  let other_contract_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":true}],"allow_extra":false,"enforce_order":false}
  let other_contract = fixture("other-contract.json", other_contract_json)
  let contract_changed = command(
    ["batch", other_contract, dir, "--retry-from", good_report_path],
    2,
  )
  assert_true(contract_changed.stderr.contains("contract changed"))

  // 5. Reject policy change during retry (exit 2).
  let policy_changed = command(
    ["batch", payments, dir, "--retry-from", good_report_path, "--strict"],
    2,
  )
  assert_true(policy_changed.stderr.contains("policy changed"))

  // 6. Reject cancelled / tampered / zero-failure / path-escaping / duplicate-path historical reports.
  let cancelled_json =
    #|{"report_version":1,"summary":{"total_discovered":2,"total_selected":2,"processed":0,"compatible":0,"incompatible":0,"parse_errors":0,"read_errors":0,"complete":false,"cancelled":true},"results":[]}
  let cancelled_report = write_nested_bytes(
    dir,
    "cancelled.json",
    @utf8.encode(cancelled_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", cancelled_report], 2).stderr.contains(
      "cancelled",
    ),
  )

  let zero_fail_json =
    #|{"report_version":1,"summary":{"total_discovered":1,"total_selected":1,"processed":1,"compatible":1,"incompatible":0,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"ok.csv","status":"Compatible"}]}
  let zero_fail_report = write_nested_bytes(
    dir,
    "all-ok-report.json",
    @utf8.encode(zero_fail_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", zero_fail_report], 2).stderr.contains(
      "no failed files",
    ),
  )

  let escape_json =
    #|{"report_version":1,"summary":{"total_discovered":1,"total_selected":1,"processed":1,"compatible":0,"incompatible":1,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"../secret.csv","status":"Incompatible"}]}
  let escape_report = write_nested_bytes(
    dir,
    "escape-report.json",
    @utf8.encode(escape_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", escape_report], 2).stderr.contains(
      "escape",
    ),
  )

  let tampered_json =
    #|{"report_version":1,"summary":{"total_discovered":1,"total_selected":1,"processed":1,"compatible":1,"incompatible":0,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"bad.csv","status":"Incompatible"}]}
  let tampered_report = write_nested_bytes(
    dir,
    "tampered-report.json",
    @utf8.encode(tampered_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", tampered_report], 2).stderr.contains(
      "do not match",
    ),
  )

  // 7. Legacy v1 report works in lenient mode, rejected under --strict.
  let legacy_v1_json =
    #|{"summary":{"total_discovered":2,"total_selected":2,"processed":2,"compatible":1,"incompatible":1,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"ok.csv","status":"Compatible"},{"path":"bad.csv","status":"Incompatible"}]}
  let legacy_v1 = write_nested_bytes(
    dir,
    "legacy-v1.json",
    @utf8.encode(legacy_v1_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", legacy_v1, "--strict"], 2).stderr.contains(
      "legacy batch report",
    ),
  )
  ignore(command(["batch", payments, dir, "--retry-from", legacy_v1], 1))
  remove_dir_recursive(dir)
}

///|
test "retry of a recovered empty directory preserves the report's empty guard" {
  let root = create_workspace()
  ignore(write_fixture(root, "recovered/ignored.txt", b"not a CSV"))
  let prepared = read_contract(payments)
  for guarded in [true, false] {
    let report = prepared.check_batch_with_options(
      [],
      _ => Csv("unused"),
      scan_errors=[
        { path: "recovered", kind: "directory_read_error", error: "EACCES", },
      ],
      options={ mode: "full", fail_on_empty: guarded, },
    )
    let path = write_fixture(
      root,
      "retry.json",
      @utf8.encode(report.to_json().stringify()),
    )
    let args = ["batch", payments, root, "--retry-from", path, "--json"]
    let mismatch = args.copy()
    if guarded {
      args.push("--fail-on-empty")
    } else {
      mismatch.push("--fail-on-empty")
    }
    assert_true(command(mismatch, 2).stderr.contains("fail_on_empty"))
    let out = command(args, if guarded { 1 } else { 0 })
    let json = @json.parse(out.stdout)
    assert_true(
      json is { "summary": { "empty_failed": value, .. }, .. } &&
      value == Json::boolean(guarded),
    )
  }
}

///|
test "directory retries count excluded files and distinguish empty reasons" {
  let root = create_workspace()
  let prepared = read_contract(payments)
  let filter = {
    ..@drift.BatchFilter::default(),
    include_names: ["wanted*.csv"],
  }
  let report = prepared.check_batch_with_options(
    [],
    _ => Csv("unused"),
    filter~,
    scan_errors=[
      { path: "restored", kind: "directory_read_error", error: "EACCES", },
    ],
    options={ mode: "full", fail_on_empty: true, },
  )
  let path = write_fixture(
    root,
    "report.json",
    @utf8.encode(report.to_json().stringify()),
  )
  let args = [
    "batch", payments, root, "--retry-from", path, "--json", "--fail-on-empty",
  ]
  for
    (file, count, reason) in [
      ("a.txt", 1, "no_matching_files"),
      ("b.csv", 2, "all_filtered_out"),
    ] {
    ignore(write_fixture(root, "restored/" + file, b"wrong"))
    let json = @json.parse(command(args, 1).stdout)
    guard json is { "summary": summary, .. } else { fail("missing summary") }
    let stats : @drift.BatchSummary = @json.from_json(summary)
    assert_eq(stats.total_discovered, count)
    assert_eq(stats.total_selected, 0)
    assert_eq(stats.empty_reason, Some(reason))
    assert_true(stats.empty_failed)
  }
  ignore(
    write_fixture(
      root, "restored/wanted.csv", b"transaction_id,amount,settled_at",
    ),
  )
  let result = @json.parse(command(args, 0).stdout)
  guard result is { "summary": summary, .. } else { fail("missing summary") }
  let stats : @drift.BatchSummary = @json.from_json(summary)
  assert_eq(stats.total_discovered, 3)
  assert_eq(stats.total_selected, 1)
  assert_eq(stats.compatible, 1)
}

///|
test "batch and retry reports omit the resolved scan root on access errors" {
  let root = create_workspace()
  let prepared = read_contract(payments)
  let report = prepared.check_batch_with_options(["bad.csv"], _ => Csv("wrong"))
  let path = write_fixture(
    root,
    "retry.json",
    @utf8.encode(report.to_json().stringify()),
  )
  ignore(write_fixture(root, "bad.csv", b"wrong"))
  for op in ["stat_denied", "eacces"] {
    let target = if op == "stat_denied" {
      root
    } else {
      node_join_path(root, "private-folder")
    }
    ignore(write_fixture(root, "private-folder/file.csv", b"wrong"))
    let rules = ToJson::to_json([
      { "target": Json::string(target), "op": Json::string(op) },
    ]).stringify()
    let mut out = ""
    with_dir_faults(rules, () => {
      let args = if op == "stat_denied" {
        ["batch", payments, root, "--retry-from", path, "--json"]
      } else {
        ["batch", payments, root + "/.", "--json"]
      }
      out = try! command_in_process(args, 1).stdout
    })
    guard @json.parse(out)
      is { "scan_errors": [{ "error": String(msg), .. }], .. } else {
      fail("missing scan error")
    }
    assert_false(msg.contains(root))
    assert_true(
      msg.contains(if op == "stat_denied" { "EPERM" } else { "EACCES" }),
    )
  }
}
