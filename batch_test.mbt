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
  assert_true(second.format_text().contains("Batch inspection PASSED"))
}

///|
test "extract_failed_paths rejects malformed report JSON" {
  for
    bad in [
      "[]", "{}", "{\"results\":[1]}", "{\"results\":[{\"path\":\"a.csv\",\"status\":\"Unknown\"}]}",
    ] {
    let outcome = Ok(@exportdrift.extract_failed_paths(bad)) catch {
      e => Err(e)
    }
    assert_true(outcome is Err(_), msg=bad)
  }
}
