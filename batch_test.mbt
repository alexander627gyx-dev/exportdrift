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
