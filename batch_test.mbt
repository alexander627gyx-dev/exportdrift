///|
fn batch_test_contract() -> @exportdrift.PreparedContract raise {
  let json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":["交易编号"],"required":true},
    #|   {"name":"amount","aliases":["金额"],"required":true}
    #| ]}
  @exportdrift.PreparedContract::parse(json)
}

///|
test "batch filter supports extensions, file names, path globs, and exclusions" {
  let default_filter = @exportdrift.BatchFilter::default()
  assert_true(default_filter.matches_path("2026/12/payments.csv"))
  assert_true(default_filter.matches_path("2026\\12\\PAYMENTS.CSV"))
  assert_false(default_filter.matches_path("2026/12/readme.txt"))

  let custom : @exportdrift.BatchFilter = {
    extensions: ["csv", ".tsv"],
    include_names: ["payments_*", "refund_?.tsv"],
    exclude_names: ["*_tmp.*"],
    include_paths: ["2026/**"],
    exclude_paths: ["**/archive/**"],
  }
  assert_true(custom.matches_path("2026/12/payments_dec.csv"))
  assert_true(custom.matches_path("./2026/refund_1.tsv"))
  assert_false(custom.matches_path("2025/12/payments_dec.csv"))
  assert_false(custom.matches_path("2026/archive/payments_dec.csv"))
  assert_false(custom.matches_path("2026/12/payments_tmp.csv"))
  assert_false(custom.matches_path("2026/12/other.csv"))

  // Pathological glob completes deterministically without backtracking blowup.
  let stress : @exportdrift.BatchFilter = {
    extensions: [],
    include_names: ["a*a*a*a*a*a*a*a*b"],
    exclude_names: [],
    include_paths: ["**/x/**/x/**/x/**/y/*"],
    exclude_paths: [],
  }
  assert_false(stress.matches_path("x/x/x/x/x/x/x/z/" + "a".repeat(80)))
  assert_true(stress.matches_path("x/x/x/x/y/" + "a".repeat(80) + "b"))
}

///|
test "check_batch isolates per-file failures, emits progress, and summarizes statuses" {
  let prepared = batch_test_contract()
  let paths = [
    "good/ok.csv", "good/alias.csv", "bad/missing.csv", "bad/broken-quote.csv", "bad/io-error.csv",
    "bad/parse-override.csv", "ignored/notes.txt",
  ]
  let progress_events : Array[@exportdrift.BatchProgress] = []
  let report = prepared.check_batch(
    paths,
    fn(path) {
      match path {
        "good/ok.csv" => Csv("id,amount\n1,10")
        "good/alias.csv" => Header(["金额", "交易编号", "备注"])
        "bad/missing.csv" => Csv("id\n1")
        "bad/broken-quote.csv" => Csv("\"id,amount")
        "bad/io-error.csv" => ReadFailure("invalid UTF-8")
        "bad/parse-override.csv" =>
          ParseFailure("CSV header exceeds 65536 bytes")
        _ => ReadFailure("unexpected path")
      }
    },
    on_progress=fn(ev) { progress_events.push(ev) },
  )

  assert_false(report.all_compatible())
  assert_eq(report.summary.total_discovered, 7)
  assert_eq(report.summary.total_selected, 6)
  assert_eq(report.summary.processed, 6)
  assert_eq(report.summary.compatible, 2)
  assert_eq(report.summary.incompatible, 1)
  assert_eq(report.summary.parse_errors, 2)
  assert_eq(report.summary.read_errors, 1)
  assert_false(report.summary.cancelled)
  assert_true(report.summary.complete)
  assert_eq(progress_events.length(), 6)
  assert_eq(progress_events[0].processed, 1)
  assert_eq(progress_events[5].processed, 6)

  // Failed paths preserve deterministic order and survive JSON round-trip.
  let expected_failed = [
    "bad/missing.csv", "bad/broken-quote.csv", "bad/io-error.csv", "bad/parse-override.csv",
  ]
  assert_eq(report.failed_paths(), expected_failed)
  let json_text = report.to_json().stringify(indent=2)
  assert_eq(@exportdrift.extract_failed_paths(json_text), expected_failed)

  let text = report.format_text()
  assert_true(text.contains("Batch inspection FAILED"))
  assert_true(text.contains("[Compatible] (2)"))
  assert_true(text.contains("[Incompatible] (1)"))
  assert_true(text.contains("[ParseError] (2)"))
  assert_true(text.contains("[ReadError] (1)"))
  assert_true(text.contains("missing_required"))
  assert_true(text.contains("invalid UTF-8"))
}

///|
test "cancellation stops batch cleanly and never reports all_compatible" {
  let prepared = batch_test_contract()
  let token = @exportdrift.CancellationToken::new()
  let paths = ["a.csv", "b.csv", "c.csv", "d.csv"]
  let visited : Array[String] = []
  let report = prepared.check_batch(
    paths,
    fn(path) {
      visited.push(path)
      Csv("id,amount\n1,2")
    },
    on_progress=fn(ev) { if ev.processed == 2 { token.cancel() } },
    cancel=token,
  )

  assert_eq(visited, ["a.csv", "b.csv"])
  assert_true(report.summary.cancelled)
  assert_false(report.summary.complete)
  assert_eq(report.summary.processed, 2)
  assert_eq(report.summary.compatible, 2)
  // Even though both processed files were compatible, cancellation forbids pass.
  assert_false(report.all_compatible())
  assert_true(report.format_text().contains("CANCELLED"))

  // Pre-cancelled token processes zero files and still fails all_compatible.
  let pre = @exportdrift.CancellationToken::new()
  pre.cancel()
  let zero = prepared.check_batch(paths, fn(_) { Csv("id,amount") }, cancel=pre)
  assert_eq(zero.summary.processed, 0)
  assert_true(zero.summary.cancelled)
  assert_false(zero.summary.complete)
  assert_false(zero.all_compatible())
}

///|
test "recheck_failed re-evaluates only failed files and succeeds once fixed" {
  let prepared = batch_test_contract()
  let first = prepared.check_batch(["ok.csv", "fix-me.csv", "still-bad.csv"], fn(
    path,
  ) {
    match path {
      "ok.csv" => Csv("id,amount")
      "fix-me.csv" => Csv("id")
      _ => ReadFailure("EACCES")
    }
  })
  assert_eq(first.failed_paths(), ["fix-me.csv", "still-bad.csv"])

  let checked : Array[String] = []
  let second = prepared.recheck_failed(first, fn(path) {
    checked.push(path)
    match path {
      "fix-me.csv" => Csv("交易编号,金额")
      _ => Csv("id,amount")
    }
  })
  assert_eq(checked, ["fix-me.csv", "still-bad.csv"])
  assert_true(second.all_compatible())
  assert_eq(second.summary.processed, 2)
  assert_eq(second.summary.compatible, 2)
  assert_true(second.format_text().contains("Batch retry PASSED"))
}

///|
test "directory scan errors mark batch incomplete and bypass file filters" {
  let prepared = batch_test_contract()
  let scan_errs : Array[@exportdrift.ScanError] = [
    {
      path: "restricted/nested",
      kind: "directory_read_error",
      error: "EACCES",
    },
    { path: "vanished", kind: "directory_missing", error: "ENOENT", },
  ]
  // Even if filter selects only ok.csv and every selected file is compatible,
  // scan_errors are never dropped and prevent all_compatible() / complete.
  let report = prepared.check_batch_with_options(
    ["ok.csv", "other.txt"],
    fn(_) { Csv("id,amount\n1,2") },
    filter={ ..@exportdrift.BatchFilter::default(), include_names: ["ok.csv"], },
    scan_errors=scan_errs,
  )
  assert_true(report.summary.finished)
  assert_false(report.summary.scan_complete)
  assert_false(report.summary.complete)
  assert_eq(report.summary.scan_errors, 2)
  assert_eq(report.summary.compatible, 1)
  assert_false(report.all_compatible())
  assert_true(report.has_failures())
  assert_eq(report.failed_directories(), ["restricted/nested", "vanished"])

  let text = report.format_text()
  assert_true(text.contains("INCOMPLETE (directory scan errors)"))
  assert_true(text.contains("[DirectoryScanError] (2)"))
  assert_true(text.contains("restricted/nested"))
  assert_false(text.contains("PASSED"))

  // All directories unreadable -> empty_reason is "scan_failed", not "empty_directory".
  let all_failed = prepared.check_batch_with_options(
    [],
    fn(_) { ReadFailure("unused") },
    scan_errors=[{ path: ".", kind: "root_read_error", error: "EACCES", }],
  )
  assert_eq(all_failed.summary.empty_reason, Some("scan_failed"))
  assert_false(all_failed.all_compatible())
  assert_false(all_failed.summary.complete)
}

///|
test "empty task protection distinguishes empty directory, unmatched extensions, and filtered-out files" {
  let prepared = batch_test_contract()

  let empty_dir = prepared.check_batch_with_options(
    [],
    fn(_) { Csv("id,amount") },
    options={ fail_on_empty: false, mode: "full", },
  )
  assert_eq(empty_dir.summary.empty_reason, Some("empty_directory"))
  assert_false(empty_dir.summary.empty_failed)
  assert_true(empty_dir.all_compatible())
  assert_true(
    empty_dir
    .format_text()
    .contains("COMPLETED (0 files selected: empty_directory)"),
  )

  let empty_strict = prepared.check_batch_with_options(
    [],
    fn(_) { Csv("id,amount") },
    policy=@exportdrift.CheckPolicy::strict(),
  )
  assert_eq(empty_strict.summary.empty_reason, Some("empty_directory"))
  assert_true(empty_strict.summary.empty_failed)
  assert_false(empty_strict.all_compatible())

  let no_csv = prepared.check_batch_with_options(
    ["notes.txt", "readme.md"],
    fn(_) { Csv("id,amount") },
    options={ fail_on_empty: true, mode: "full", },
  )
  assert_eq(no_csv.summary.empty_reason, Some("no_matching_files"))
  assert_true(no_csv.summary.empty_failed)
  assert_false(no_csv.all_compatible())

  let filtered_all = prepared.check_batch_with_options(
    ["sales.csv", "refund.csv"],
    fn(_) { Csv("id,amount") },
    filter={
      ..@exportdrift.BatchFilter::default(),
      include_names: ["payments_*"],
    },
    options={ fail_on_empty: true, mode: "full", },
  )
  assert_eq(filtered_all.summary.empty_reason, Some("all_filtered_out"))
  assert_true(filtered_all.summary.empty_failed)
  assert_false(filtered_all.all_compatible())
}

///|
test "parse_retry_report enforces completeness, count consistency, contract/policy binding, and safe paths" {
  let prepared = batch_test_contract()
  let policy = @exportdrift.CheckPolicy::default()
  let failed_report = prepared.check_batch_with_options(
    ["ok.csv", "bad.csv"],
    fn(p) { if p == "ok.csv" { Csv("id,amount") } else { Csv("id") } },
    policy~,
    scan_errors=[
      { path: "sub/locked", kind: "directory_read_error", error: "EACCES", },
    ],
  )
  let json = failed_report.to_json().stringify()

  // Valid v2 report extracts both failed files and failed directories.
  let plan = @exportdrift.parse_retry_report(
    json,
    prepared,
    current_policy=Some(policy),
  )
  assert_eq(plan.report_version, 2)
  assert_false(plan.is_legacy)
  assert_eq(plan.failed_files, ["bad.csv"])
  assert_eq(plan.failed_dirs, ["sub/locked"])

  // Contract change blocks retry and demands full scan.
  let other_contract = @exportdrift.PreparedContract::parse(
    (
      #|{"version":1,"delimiter":"semicolon","allow_extra":true,"enforce_order":false,
      #| "columns":[{"name":"id","aliases":[],"required":true}]}
    ),
  )
  assert_true(
    (Ok(@exportdrift.parse_retry_report(json, other_contract)) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )

  // Policy change blocks retry and demands full scan.
  assert_true(
    (Ok(
      @exportdrift.parse_retry_report(
        json,
        prepared,
        current_policy=Some(@exportdrift.CheckPolicy::strict()),
      ),
    ) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )

  // Cancelled report is rejected.
  let token = @exportdrift.CancellationToken::new()
  token.cancel()
  let cancelled = prepared.check_batch(
    ["a.csv"],
    fn(_) { Csv("id,amount") },
    cancel=token,
  )
  assert_true(
    (Ok(
      @exportdrift.parse_retry_report(cancelled.to_json().stringify(), prepared),
    ) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )

  // Report with zero failures cannot drive an empty retry pretending full pass.
  let all_ok = prepared.check_batch(["a.csv"], fn(_) { Csv("id,amount") })
  assert_true(
    (Ok(@exportdrift.parse_retry_report(all_ok.to_json().stringify(), prepared)) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )

  // Tampered counts, duplicate paths, absolute paths, and parent escapes are rejected.
  let tampered_counts = json.replace(
    old="\"compatible\":1",
    new="\"compatible\":2",
  )
  assert_true(
    (Ok(@exportdrift.parse_retry_report(tampered_counts, prepared)) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )
  let escaping = json.replace(old="\"bad.csv\"", new="\"../escape.csv\"")
  assert_true(
    (Ok(@exportdrift.parse_retry_report(escaping, prepared)) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )
  let abs_win = json.replace(old="\"bad.csv\"", new="\"C:/secret.csv\"")
  assert_true(
    (Ok(@exportdrift.parse_retry_report(abs_win, prepared)) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )

  // Legacy report (no report_version/metadata) works in lenient mode with warning,
  // and is rejected under strict_binding=true.
  let legacy_json =
    #|{"summary":{"total_discovered":2,"total_selected":2,"processed":2,"compatible":1,"incompatible":1,"parse_errors":0,"read_errors":0,"cancelled":false,"complete":true},
    #| "results":[{"path":"ok.csv","status":"Compatible"},{"path":"bad.csv","status":"Incompatible"}]}
  let legacy_plan = @exportdrift.parse_retry_report(legacy_json, prepared)
  assert_true(legacy_plan.is_legacy)
  assert_eq(legacy_plan.failed_files, ["bad.csv"])
  assert_false(legacy_plan.warnings.is_empty())
  assert_true(
    (Ok(
      @exportdrift.parse_retry_report(
        legacy_json,
        prepared,
        strict_binding=true,
      ),
    ) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidRetryReport(_)),
  )
}

///|
test "extract_failed_paths rejects malformed report JSON" {
  for
    bad in [
      "[]", "{}", "{\"results\":[1]}", "{\"results\":[{\"path\":\"a.csv\",\"status\":\"Unknown\"}]}",
      "{\"summary\":{\"cancelled\":true},\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
      "{\"summary\":{\"finished\":false},\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
      "{\"summary\":{\"complete\":false},\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
      "{\"results\":[{\"path\":\"../escape.csv\",\"status\":\"Incompatible\"}]}",
      "{\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"},{\"path\":\"a.csv\",\"status\":\"ReadError\"}]}",
    ] {
    let outcome = Ok(@exportdrift.extract_failed_paths(bad)) catch {
      e => Err(e)
    }
    assert_true(outcome is Err(_), msg=bad)
  }
}

///|
test "parse_retry_report validates structural integrity, path safety, and metadata consistency" {
  let prepared = batch_test_contract()
  let bad_reports : Array[String] = [
    "{not json", "[]", "{\"report_version\":\"two\",\"summary\":{},\"results\":[]}",
    "{\"report_version\":99,\"summary\":{},\"results\":[]}", "{\"summary\":1,\"results\":[]}",
    "{\"summary\":{},\"results\":1}",
    // unfinished / inconsistent counters
     "{\"report_version\":2,\"summary\":{\"total_discovered\":1,\"total_selected\":2,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":true,\"scan_complete\":true,\"complete\":true},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":2,\"total_selected\":2,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":true,\"scan_complete\":true,\"complete\":true},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":2,\"total_selected\":2,\"processed\":2,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":true,\"scan_complete\":true,\"complete\":true},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":false,\"scan_complete\":true,\"complete\":false},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    // scan_errors / scan_complete / complete contradictions
     "{\"report_version\":2,\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":1,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":true,\"scan_complete\":true,\"complete\":false},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    // duplicate scan_errors, missing metadata, bad result entries, duplicate files, unknown status, path attacks
     "{\"report_version\":2,\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":2,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[{\"path\":\"sub\",\"kind\":\"directory_read_error\",\"error\":\"EACCES\"},{\"path\":\"./sub\",\"kind\":\"directory_read_error\",\"error\":\"EACCES\"}],\"results\":[]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":0,\"cancelled\":false,\"finished\":true,\"scan_complete\":true,\"complete\":true},\"scan_errors\":[],\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"summary\":{\"total_discovered\":2,\"total_selected\":2,\"processed\":2,\"compatible\":0,\"incompatible\":2,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"a.csv\",\"status\":\"Incompatible\"},{\"path\":\"./a.csv\",\"status\":\"Incompatible\"}]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"/etc/passwd\",\"status\":\"Incompatible\"}]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"\",\"status\":\"Incompatible\"}]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"a\\u0000b.csv\",\"status\":\"Incompatible\"}]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"a.csv\",\"status\":\"Weird\"}]}",
  ]
  for raw in bad_reports {
    let outcome = Ok(@exportdrift.parse_retry_report(raw, prepared)) catch {
      e => Err(e)
    }
    assert_true(outcome is Err(@exportdrift.InvalidRetryReport(_)), msg=raw)
  }
  // Valid legacy report with leading BOM and backslash paths normalizes cleanly.
  let bom_legacy = "\u{feff}{\"summary\":{\"total_discovered\":2,\"total_selected\":2,\"processed\":2,\"compatible\":0,\"incompatible\":0,\"parse_errors\":1,\"read_errors\":1,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"sub\\\\parse.csv\",\"status\":\"parse_error\"},{\"path\":\"sub/read.csv\",\"status\":\"read_error\"}]}"
  let plan = @exportdrift.parse_retry_report(bom_legacy, prepared)
  assert_eq(plan.failed_files, ["sub/parse.csv", "sub/read.csv"])
  assert_eq(@exportdrift.BatchStatus::Compatible.label(), "compatible")
  assert_eq(@exportdrift.BatchStatus::Incompatible.label(), "incompatible")
  assert_eq(@exportdrift.BatchStatus::ParseError.label(), "parse_error")
  assert_eq(@exportdrift.BatchStatus::ReadError.label(), "read_error")
}

///|
test "parse_retry_report rejects changed fail_on_empty setting" {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id","aliases":[],"required":true}]}
  let prepared = @exportdrift.PreparedContract::parse(schema)
  let report = prepared.check_batch_with_options(
    ["bad.csv"],
    _ => Header(["wrong"]),
    options={ fail_on_empty: true, mode: "full", },
  )
  let raw = report.to_json().stringify()
  let ok_plan = @exportdrift.parse_retry_report(
    raw,
    prepared,
    current_fail_on_empty=Some(true),
  )
  assert_eq(ok_plan.failed_files, ["bad.csv"])
  let mismatch = Ok(
    @exportdrift.parse_retry_report(
      raw,
      prepared,
      current_fail_on_empty=Some(false),
    ),
  ) catch {
    e => Err(e)
  }
  match mismatch {
    Err(@exportdrift.InvalidRetryReport(msg)) =>
      assert_true(msg.contains("fail_on_empty"))
    _ => fail("expected InvalidRetryReport for fail_on_empty mismatch")
  }
}

///|
test "file retries cannot turn cancelled or empty failed batches into passes" {
  let prepared = batch_test_contract()
  let token = @exportdrift.CancellationToken::new()
  let partial = prepared.check_batch(
    ["bad.csv", "unseen.csv"],
    _ => Csv("id"),
    on_progress=_ => token.cancel(),
    cancel=token,
  )
  let empty = prepared.check_batch_with_options([], _ => Csv("id"), options={
    mode: "full",
    fail_on_empty: true,
  })
  let loaded = []
  for previous in [partial, empty] {
    let retry = prepared.recheck_failed(previous, p => {
      loaded.push(p)
      Csv("id,amount")
    })
    assert_false(retry.all_compatible())
    assert_eq(retry.summary.cancelled, previous.summary.cancelled)
    assert_eq(retry.summary.empty_failed, previous.summary.empty_failed)
    let explicit = prepared.recheck_failed_with_policy(
      previous,
      _ => Csv("id,amount"),
      @exportdrift.CheckPolicy::default(),
    )
    assert_false(explicit.all_compatible())
  }
  assert_true(loaded.is_empty())
}

///|
test "file retries retain filters for later directory recovery" {
  let prepared = batch_test_contract()
  let filter = {
    ..@exportdrift.BatchFilter::default(),
    include_names: ["pay*.csv"],
  }
  let original = prepared.check_batch_with_options(
    ["pay.csv", "other.csv"],
    _ => Csv("id"),
    filter~,
    scan_errors=[
      { path: "restricted", kind: "directory_read_error", error: "EACCES", },
    ],
    options={ mode: "full", fail_on_empty: true, },
  )
  let retry = prepared.recheck_failed(original, _ => Csv("id"))
  let again = prepared.recheck_failed_with_policy(
    retry,
    _ => Csv("id,amount"),
    @exportdrift.CheckPolicy::default(),
  )
  for report in [retry, again] {
    let plan = @exportdrift.parse_retry_report(
      report.to_json().stringify(),
      prepared,
    )
    assert_eq(plan.filter, Some(filter))
    assert_eq(plan.failed_dirs, ["restricted"])
    assert_true(report.metadata.fail_on_empty)
    assert_eq(report.summary.processed, 1)
    assert_false(report.all_compatible())
  }
}

///|
test "file retry keeps the original strict policy unless explicitly overridden" {
  let prepared = batch_test_contract()
  let original = prepared.check_batch_with_policy(
    ["dirty.csv"],
    _ => Csv("id,amount, extra"),
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(original.all_compatible())
  let retried = prepared.recheck_failed(original, _ => Csv("id,amount, extra"))
  assert_false(retried.all_compatible())
  assert_eq(retried.metadata.policy, original.metadata.policy)
  let relaxed = prepared.recheck_failed_with_policy(
    original,
    _ => Csv("id,amount, extra"),
    @exportdrift.CheckPolicy::default(),
  )
  assert_true(relaxed.all_compatible())
}

///|
test "retry rejects contradictory completion flags and v2 binding downgrade" {
  let prepared = batch_test_contract()
  let incomplete = prepared
    .check_batch_with_options(["bad.csv"], _ => Csv("id"), scan_errors=[
      { path: "missing", kind: "directory_missing", error: "ENOENT", },
    ])
    .to_json()
    .stringify()
  let full = prepared
    .check_batch(["bad.csv"], _ => Csv("id"))
    .to_json()
    .stringify()
  for
    invalid in [
      incomplete.replace(old="\"complete\":false", new="\"complete\":true"),
      full.replace(old="\"report_version\":2", new="\"report_version\":1"),
      full.replace(old="\"report_version\":2,", new=""),
      full.replace(old="\"empty_failed\":false", new="\"empty_failed\":true"),
    ] {
    let outcome = Ok(@exportdrift.parse_retry_report(invalid, prepared)) catch {
      e => Err(e)
    }
    assert_true(outcome is Err(@exportdrift.InvalidRetryReport(_)))
  }
}

///|
test "batch filter metadata preserves selection across callbacks and retries" {
  let prepared = batch_test_contract()
  let filter = {
    ..@exportdrift.BatchFilter::default(),
    include_names: ["pay*.csv"],
  }
  let report = prepared.check_batch(
    ["pay.csv", "other.csv"],
    _ => Csv("id"),
    filter~,
    on_progress=_ => filter.include_names.clear(),
  )
  assert_eq(report.metadata.filter.include_names, ["pay*.csv"])
  let retry = prepared.recheck_failed(report, _ => Csv("id"))
  report.metadata.filter.include_names.push("other.csv")
  assert_eq(retry.metadata.filter.include_names, ["pay*.csv"])
  let plan = @exportdrift.parse_retry_report(
    retry.to_json().stringify(),
    prepared,
  )
  assert_false(plan.filter.unwrap().matches_path("other.csv"))
}

///|
test "extract_failed_paths validates summary counts while supporting results-only input" {
  let prepared = batch_test_contract()
  let json = prepared
    .check_batch(["bad.csv"], _ => Csv("id"))
    .to_json()
    .stringify()
  for
    invalid in [
      json.replace(old="\"processed\":1", new="\"processed\":2"),
      json.replace(old="\"incompatible\":1", new="\"incompatible\":0"),
      json.replace(old="\"total_selected\":1", new="\"total_selected\":0"),
      json.replace(old="\"scan_complete\":true", new="\"scan_complete\":false"),
      "{\"summary\":\"wrong\",\"results\":[]}",
    ] {
    let result = Ok(@exportdrift.extract_failed_paths(invalid)) catch {
      e => Err(e)
    }
    assert_true(result is Err(_))
  }
  assert_eq(
    @exportdrift.extract_failed_paths(
      "{\"results\":[{\"path\":\"x.csv\",\"status\":\"parse_error\"}]}",
    ),
    ["x.csv"],
  )
  let good = prepared.check_batch(["ok.csv"], _ => Csv("id,amount"))
  assert_true(
    @exportdrift.extract_failed_paths(good.to_json().stringify()).is_empty(),
  )
}

///|
test "relative report paths cannot turn drive-qualified after dot prefix normalization" {
  for raw in ["./C:/bad.csv", ".\\d:\\bad.csv", "././z:bad.csv"] {
    let result = Ok(@exportdrift.validate_report_relative_path(raw)) catch {
      e => Err(e)
    }
    assert_true(result is Err(@exportdrift.InvalidRetryReport(_)))
  }
  let valid = "./".repeat(10000) + "data//2026\\ok.csv"
  assert_eq(
    @exportdrift.validate_report_relative_path(valid),
    "data/2026/ok.csv",
  )
  assert_eq(@exportdrift.normalize_batch_path("/./data"), "./data")
}

///|
test "retry and failed path extraction require exact report versions and counts" {
  let prepared = batch_test_contract()
  let report = prepared
    .check_batch(["bad.csv"], _ => Csv("id"))
    .to_json()
    .stringify()
  for
    invalid in [
      report.replace(
        old="\"report_version\":2",
        new="\"report_version\":2.0000000000000001",
      ),
      report.replace(
        old="\"processed\":1",
        new="\"processed\":0.99999999999999999",
      ),
      report.replace(old="\"read_errors\":0", new="\"read_errors\":1e-999"),
    ] {
    let retry = Ok(@exportdrift.parse_retry_report(invalid, prepared)) catch {
      e => Err(e)
    }
    assert_true(retry is Err(@exportdrift.InvalidRetryReport(_)))
    let files = Ok(@exportdrift.extract_failed_paths(invalid)) catch {
      e => Err(e)
    }
    assert_true(files is Err(_))
  }
  let exact = report
    .replace(old="\"processed\":1", new="\"processed\":100e-2")
    .replace(old="\"report_version\":2", new="\"report_version\":0.020e2")
  assert_eq(@exportdrift.parse_retry_report(exact, prepared).failed_files, [
    "bad.csv",
  ])
}

///|
test "glob filters agree on Unicode names, nested wildcards and empty selection reasons" {
  let prepared = batch_test_contract()
  let filter : @exportdrift.BatchFilter = {
    extensions: ["CsV", "tsv"],
    include_names: ["p**?.*", "exact.csv"],
    include_paths: ["./data/**/**/p*", "data/exact.csv"],
    exclude_paths: ["**/skip/**"],
    exclude_names: ["p_tmp.*"],
  }
  let paths = [
    "data/p🧾.CSV", "data/p.CSV", "data/2026/12/p中.tsv", "data/exact.csv", "data/skip/p2.csv",
    "data\\p_tmp.csv", "data/p.txt", "other/p3.csv",
  ]
  let selected = ["data/p🧾.CSV", "data/2026/12/p中.tsv", "data/exact.csv"]
  assert_eq(paths.filter(p => filter.matches_path(p)), selected)
  let report = prepared.check_batch(paths, _ => Csv("id,amount"), filter~)
  assert_eq(report.results.map(r => r.path), selected)
  let none = prepared.check_batch(
    ["data/p.txt"],
    _ => Csv("id,amount"),
    filter~,
  )
  assert_eq(none.summary.empty_reason, Some("no_matching_files"))
  let excluded = prepared.check_batch(
    ["data/skip/p2.csv"],
    _ => Csv("id,amount"),
    filter~,
  )
  assert_eq(excluded.summary.empty_reason, Some("all_filtered_out"))
}

///|
test "batch text escapes controls in file paths, directory issues and loader messages" {
  let path = "part\nname.csv"
  let report = batch_test_contract().check_batch_with_options(
    [path],
    _ => ReadFailure("failed\r\nnext\u{1b}[32m"),
    scan_errors=[
      {
        path: "folder\u{2028}two",
        kind: "read_error",
        error: "unexpected\u{85}break",
      },
    ],
  )
  let text = report.format_text()
  assert_true(text.contains("part\\nname.csv"))
  assert_true(text.contains("failed\\r\\nnext\\u001b[32m"))
  assert_true(text.contains("folder\\u2028two"))
  assert_true(text.contains("unexpected\\u0085break"))
  assert_eq(report.failed_paths(), [path])
  assert_eq(@exportdrift.extract_failed_paths(report.to_json().stringify()), [
    path,
  ])
}

///|
test "v2 retries reject failed files outside the stored selection" {
  let prepared = batch_test_contract()
  let report = prepared
    .check_batch(["in/pay.csv"], _ => Csv("id"), filter={
      ..@exportdrift.BatchFilter::default(),
      include_paths: ["in/**"],
      exclude_names: ["skip*"],
    })
    .to_json()
    .stringify()
  assert_eq(@exportdrift.parse_retry_report(report, prepared).failed_files, [
    "in/pay.csv",
  ])
  for other in ["in/pay.txt", "in/skip.csv", "out/pay.csv"] {
    let changed = report.replace(old="in/pay.csv", new=other)
    let result = Ok(@exportdrift.parse_retry_report(changed, prepared)) catch {
      err => Err(err)
    }
    assert_true(result is Err(@exportdrift.InvalidRetryReport(_)), msg=other)
  }
}

///|
test "v2 retries reject invalid stored policy even without a current policy" {
  let prepared = batch_test_contract()
  let report = prepared.check_batch_with_policy(["x.csv"], _ => Csv("id"), {
    ..@exportdrift.CheckPolicy::default(),
    min_matched_columns: Some(1),
  })
  let bad = report
    .to_json()
    .stringify()
    .replace(old="\"min_matched_columns\":1", new="\"min_matched_columns\":-1")
  let result = Ok(@exportdrift.parse_retry_report(bad, prepared)) catch {
    err => Err(err)
  }
  assert_true(result is Err(@exportdrift.InvalidRetryReport(_)))
}

///|
test "saved retry policy rejects rounded thresholds before numeric conversion" {
  let prepared = batch_test_contract()
  let original = prepared
    .check_batch_with_policy(["x.csv"], _ => Csv("id"), {
      ..@exportdrift.CheckPolicy::default(),
      min_matched_columns: Some(1),
      min_match_ratio: Some(0.5),
    })
    .to_json()
    .stringify()
  assert_eq(@exportdrift.parse_retry_report(original, prepared).failed_files, [
    "x.csv",
  ])
  for
    (key, old_value, bad) in [
      ("min_match_ratio", "0.5", "1.00000000000000001"),
      ("min_match_ratio", "0.5", "1e-999"),
      ("min_matched_columns", "1", "1.00000000000000001"),
    ] {
    let changed = original.replace(
      old="\"\{key}\":\{old_value}",
      new="\"\{key}\":\{bad}",
    )
    assert_true(changed != original)
    let result = Ok(@exportdrift.parse_retry_report(changed, prepared)) catch {
      e => Err(e)
    }
    assert_true(result is Err(@exportdrift.InvalidRetryReport(_)), msg=bad)
  }
}

///|
test "retry thresholds accept exact integers with trailing zeros supplied by the exponent" {
  let prepared = batch_test_contract()
  let report = prepared.check_batch_with_policy(["x.csv"], _ => Csv("id"), {
    ..@exportdrift.CheckPolicy::default(),
    min_matched_columns: Some(10),
  })
  let raw = report.to_json().stringify()
  let compact = raw.replace(
    old="\"min_matched_columns\":10",
    new="\"min_matched_columns\":1e1",
  )
  assert_true(compact != raw)
  let plan = @exportdrift.parse_retry_report(
    compact,
    prepared,
    current_policy=Some(report.metadata.policy),
  )
  assert_eq(plan.failed_files, ["x.csv"])
}
