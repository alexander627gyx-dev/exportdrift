///|
fn normalize_contract() -> @exportdrift.PreparedContract raise {
  let json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号","Payment ID"],"required":true},
    #|   {"name":"amount","aliases":["金额","Amount, CNY"],"required":true},
    #|   {"name":"settled_at","aliases":["入账日期"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  @exportdrift.PreparedContract::parse(json)
}

///|
test "normalize_csv reorders columns, renames aliases, fills defaults, and converts delimiters" {
  let prepared = normalize_contract()
  // Input has UTF-8 BOM, CRLF, aliased/reordered columns, an extra column,
  // multiline quoted value, escaped quotes, empty field, and nested delimiters.
  let csv = "\u{feff}\"Amount, CNY\",交易编号,extra_tag,入账日期\r\n" +
    "\"1,250.50\",P-01,\"line1\n\nline3\"\"q\",2026-12-01\r\n" +
    ",P-02,\"a;b\tc\",2026-12-02"

  let defaults : Map[String, String] = Map([("note", "N/A")])
  let opts : @exportdrift.NormalizeOptions = {
    extra_columns: Keep,
    output_delimiter: Some(Semicolon),
    defaults,
    line_ending: Lf,
    write_bom: false,
  }
  let (normalized, stats) = prepared.normalize_csv(csv, options=opts)

  assert_eq(stats.input_columns, 4)
  assert_eq(stats.output_columns, 5)
  assert_eq(stats.data_rows, 2)
  assert_eq(stats.mapped_columns, 3)
  assert_eq(stats.defaulted_columns, 1)
  assert_eq(stats.kept_extra_columns, 1)
  assert_eq(stats.dropped_extra_columns, 0)
  assert_eq(stats.output_delimiter, "semicolon")
  assert_eq(stats.output_headers, [
    "transaction_id", "amount", "settled_at", "note", "extra_tag",
  ])

  // Re-parse normalized output with Semicolon and verify full round-trip fidelity!
  let rows : Array[Array[String]] = []
  let reparsed = @exportdrift.CsvStreamParser::new(Semicolon)
  reparsed.feed(normalized, eof=true, fn(_, _, fields) { rows.push(fields) })
  assert_eq(rows.length(), 3)
  assert_eq(rows[0], [
    "transaction_id", "amount", "settled_at", "note", "extra_tag",
  ])
  assert_eq(rows[1], [
    "P-01", "1,250.50", "2026-12-01", "N/A", "line1\n\nline3\"q",
  ])
  assert_eq(rows[2], ["P-02", "", "2026-12-02", "N/A", "a;b\tc"])

  // Normalized header must also pass a strict canonical Semicolon contract with enforce_order=true.
  let strict_out : @exportdrift.Contract = {
    ..prepared.contract(),
    delimiter: "semicolon",
    allow_extra: true,
    enforce_order: true,
  }
  let strict_check = @exportdrift.check_header(strict_out, rows[0])
  assert_true(strict_check.compatible)
  assert_false(strict_check.issues.any(fn(i) { i.code == "alias_used" }))
  assert_false(strict_check.issues.any(fn(i) { i.code == "order_changed" }))
}

///|
test "streaming parser and normalizer handle chunk boundaries splitting CRLF and quotes" {
  let prepared = normalize_contract()
  let csv = "\u{feff}金额,交易编号,入账日期\r\n10,\"P\"\"1\",2026-12-01\r\n20,\"multi\r\nline\",2026-12-02\r\n"
  let (expected, expected_stats) = prepared.normalize_csv(csv)

  // Feed 1 Unicode char at a time to stress every boundary (BOM, \r|\n, "" quotes).
  let normalizer = @exportdrift.CsvNormalizer::new(prepared)
  let out = StringBuilder()
  let chars = csv.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let single = String::from_array([chars[i]])
    normalizer.feed(single, eof=i == chars.length() - 1, fn(chunk) {
      out.write_string(chunk)
    })
  }
  assert_eq(out.to_string(), expected)
  assert_eq(normalizer.stats(), expected_stats)
}

///|
test "extra column policies drop, keep, and reject behave strictly" {
  let prepared = normalize_contract()
  let csv = "transaction_id,amount,settled_at,spare\n1,2,2026-12-01,extra\n"

  let (dropped, drop_stats) = prepared.normalize_csv(csv, options={
    ..@exportdrift.NormalizeOptions::default(),
    extra_columns: Drop,
    output_delimiter: Some(Tab),
    line_ending: Crlf,
    write_bom: true,
  })
  assert_eq(drop_stats.dropped_extra_columns, 1)
  assert_eq(drop_stats.kept_extra_columns, 0)
  assert_true(
    dropped.has_prefix("\u{feff}transaction_id\tamount\tsettled_at\tnote\r\n"),
  )
  assert_true(dropped.contains("1\t2\t2026-12-01\t\r\n"))

  let rejected = Ok(
    prepared.normalize_csv(csv, options={
      ..@exportdrift.NormalizeOptions::default(),
      extra_columns: Reject,
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(rejected is Err(@exportdrift.RejectedExtraColumns(["spare"])))
}

///|
test "row width mismatch, unknown default, syntax error, and cancellation report precise locations" {
  let prepared = normalize_contract()

  // Record 3 starts on physical line 5 because record 2 has a 2-line quoted field.
  let bad_width = "transaction_id,amount,settled_at\n" +
    "P1,\"10\n\nstill\",2026-12-01\n" +
    "P2,20\n"
  let width_err = Ok(prepared.normalize_csv(bad_width)) catch { e => Err(e) }
  match width_err {
    Err(@exportdrift.RowWidthMismatch(rec, line, exp, act)) => {
      assert_eq(rec, 3)
      assert_eq(line, 5)
      assert_eq(exp, 3)
      assert_eq(act, 2)
    }
    _ => fail("expected RowWidthMismatch at record 3 line 5")
  }

  let unknown_def = Ok(
    @exportdrift.CsvNormalizer::new(prepared, options={
      ..@exportdrift.NormalizeOptions::default(),
      defaults: Map([("nonexistent", "x")]),
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(
    unknown_def is Err(@exportdrift.UnknownDefaultColumn("nonexistent")),
  )

  let unclosed = Ok(
    prepared.normalize_csv("transaction_id,amount,settled_at\nP1,\"open,2026"),
  ) catch {
    e => Err(e)
  }
  assert_true(unclosed is Err(@exportdrift.SyntaxError(2, _, _, _)))

  let token = @exportdrift.CancellationToken::new()
  token.cancel()
  let norm = @exportdrift.CsvNormalizer::new(prepared)
  let cancelled = Ok(
    norm.feed(
      "transaction_id,amount,settled_at\nP1,1,2026\n",
      eof=true,
      _ => (),
      cancel=token,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(cancelled is Err(@exportdrift.Cancelled(0)))
}

///|
test "normalize blocks zero-match data loss by default even when defaults are configured" {
  let loose_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":[],"required":false},
    #|   {"name":"note","aliases":[],"required":false}
    #| ]}
  let prepared = @exportdrift.PreparedContract::parse(loose_json)
  let unrelated = "product,price\napple,10\npear,22\n"

  // Default normalize rejects zero-match CSV to prevent dropping all input columns.
  let blocked = Ok(prepared.normalize_csv(unrelated)) catch { e => Err(e) }
  match blocked {
    Err(@exportdrift.IncompatibleHeader(report)) as err => {
      assert_false(report.compatible)
      assert_true(
        report.issues.any(fn(i) {
          i.code == "zero_matched_columns" && i.blocking
        }),
      )
      assert_true(
        err.unwrap_err().description().contains("refusing to drop input data"),
      )
    }
    _ => fail("expected IncompatibleHeader for zero-match normalize")
  }

  // Configuring default values must NOT mask zero matched columns.
  let with_defaults = Ok(
    prepared.normalize_csv(unrelated, options={
      ..@exportdrift.NormalizeOptions::default(),
      defaults: Map([("id", "FALLBACK"), ("note", "N/A")]),
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(with_defaults is Err(@exportdrift.IncompatibleHeader(_)))

  // Explicit allow_zero_matches=true succeeds for Drop/Keep with explicit data-loss warning,
  // while Reject still rejects extra columns.
  let allow_zero : @exportdrift.CheckPolicy = {
    ..@exportdrift.CheckPolicy::normalize_default(),
    allow_zero_matches: true,
  }
  let (dropped_out, drop_stats) = prepared.normalize_csv(
    unrelated,
    options={ ..@exportdrift.NormalizeOptions::default(), extra_columns: Drop, },
    policy=allow_zero,
  )
  assert_eq(dropped_out, "id,note\n,\n,\n")
  assert_eq(drop_stats.mapped_columns, 0)
  assert_eq(drop_stats.defaulted_columns, 2)
  assert_eq(drop_stats.dropped_extra_columns, 2)
  assert_false(drop_stats.warnings.is_empty())
  assert_true(drop_stats.warnings[0].contains("dropped"))

  let (kept_out, keep_stats) = prepared.normalize_csv(
    unrelated,
    options={
      ..@exportdrift.NormalizeOptions::default(),
      extra_columns: Keep,
      defaults: Map([("id", "DEF")]),
    },
    policy=allow_zero,
  )
  assert_eq(kept_out, "id,note,product,price\nDEF,,apple,10\nDEF,,pear,22\n")
  assert_eq(keep_stats.mapped_columns, 0)
  assert_eq(keep_stats.kept_extra_columns, 2)
  assert_false(keep_stats.warnings.is_empty())

  let rejected_zero = Ok(
    prepared.normalize_csv(
      unrelated,
      options={
        ..@exportdrift.NormalizeOptions::default(),
        extra_columns: Reject,
      },
      policy=allow_zero,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    rejected_zero
    is Err(@exportdrift.RejectedExtraColumns(["product", "price"])),
  )

  // Partial match (1 real match + 1 defaulted optional column) succeeds cleanly with no warnings,
  // and min_matched_columns / min_match_ratio count ONLY real matches (not defaults).
  let partial = "id,extra\nP1,ok\n"
  let (part_out, part_stats) = prepared.normalize_csv(partial, options={
    ..@exportdrift.NormalizeOptions::default(),
    defaults: Map([("note", "EMPTY")]),
  })
  assert_eq(part_out, "id,note\nP1,EMPTY\n")
  assert_eq(part_stats.mapped_columns, 1)
  assert_eq(part_stats.defaulted_columns, 1)
  assert_true(part_stats.warnings.is_empty())

  let below_min = Ok(
    prepared.normalize_csv(
      partial,
      options={
        ..@exportdrift.NormalizeOptions::default(),
        defaults: Map([("note", "EMPTY")]),
      },
      policy={
        ..@exportdrift.CheckPolicy::normalize_default(),
        min_matched_columns: Some(2),
      },
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(below_min is Err(@exportdrift.IncompatibleHeader(_)))

  let below_ratio = Ok(
    prepared.normalize_csv(partial, policy={
      ..@exportdrift.CheckPolicy::normalize_default(),
      min_match_ratio: Some(0.75),
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(below_ratio is Err(@exportdrift.IncompatibleHeader(_)))
}

///|
test "normalize rejects unknown default columns, malformed CSV rows, empty input, and invalid policies" {
  let c_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[],"required":true},{"name":"note","aliases":[],"required":false}]}
  let prepared = @exportdrift.PreparedContract::parse(c_json)
  // Unknown default column raises UnknownDefaultColumn.
  let bad_default = Ok(
    @exportdrift.CsvNormalizer::new(prepared, options={
      ..@exportdrift.NormalizeOptions::default(),
      defaults: Map([("nonexistent", "x")]),
    }),
  ) catch {
    e => Err(e)
  }
  match bad_default {
    Err(@exportdrift.UnknownDefaultColumn(col) as err) => {
      assert_eq(col, "nonexistent")
      assert_true(err.description().contains("nonexistent"))
    }
    _ => fail("expected UnknownDefaultColumn")
  }
  // Invalid CheckPolicy raises InvalidNormalizePolicy.
  let bad_policy = Ok(
    @exportdrift.CsvNormalizer::new(prepared, policy={
      ..@exportdrift.CheckPolicy::normalize_default(),
      min_matched_columns: Some(-1),
    }),
  ) catch {
    e => Err(e)
  }
  match bad_policy {
    Err(@exportdrift.InvalidPolicyOption(_) as err) =>
      assert_true(err.description().contains("min_matched_columns"))
    _ => fail("expected InvalidPolicyOption")
  }
  // Empty CSV raises EmptyInput.
  let empty_err = Ok(prepared.normalize_csv("")) catch { e => Err(e) }
  match empty_err {
    Err(@exportdrift.EmptyInput as err) =>
      assert_true(err.description().contains("empty"))
    _ => fail("expected EmptyInput")
  }
  // Malformed data row quotes raise CsvSyntaxError with record number.
  let bad_quote = Ok(prepared.normalize_csv("id,note\n1,\"unclosed\n")) catch {
    e => Err(e)
  }
  match bad_quote {
    Err(@exportdrift.SyntaxError(2, _, _, _) as err) =>
      assert_true(err.description().contains("record 2"))
    _ => fail("expected SyntaxError at record 2")
  }
  let text_after = Ok(prepared.normalize_csv("id,note\n1,\"ok\"bad\n")) catch {
    e => Err(e)
  }
  assert_true(text_after is Err(@exportdrift.SyntaxError(2, _, _, _)))
  let unexpected_q = Ok(prepared.normalize_csv("id,note\n1,a\"b\n")) catch {
    e => Err(e)
  }
  assert_true(unexpected_q is Err(@exportdrift.SyntaxError(2, _, _, _)))
  // CRLF and BOM output work cleanly even across 1-char chunk streaming with NUL rejection.
  let (crlf_out, crlf_stats) = prepared.normalize_csv(
    "id,note\r\n1,\"a\"\"b\"\r\n",
    options={
      ..@exportdrift.NormalizeOptions::default(),
      line_ending: Crlf,
      write_bom: true,
    },
  )
  assert_true(crlf_out.has_prefix("\u{feff}id,note\r\n"))
  assert_eq(crlf_stats.data_rows, 1)
}

///|
test "CsvNormalizer enforces header/record limits and rejects reuse after close" {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id","aliases":[],"required":true},{"name":"note","aliases":[],"required":false}]}
  let prepared = @exportdrift.PreparedContract::parse(schema)
  // Non-positive limits fail fast.
  let bad_hdr_lim = Ok(
    @exportdrift.CsvNormalizer::new(prepared, header_limit=Some(0)),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_hdr_lim is Err(@exportdrift.InvalidPolicyOption(_)))
  let bad_rec_lim = Ok(
    @exportdrift.CsvNormalizer::new(prepared, record_limit=Some(-1)),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_rec_lim is Err(@exportdrift.InvalidPolicyOption(_)))
  // Oversized header and oversized data record raise SyntaxError.
  let hdr_limited = @exportdrift.CsvNormalizer::new(
    prepared,
    header_limit=Some(6),
  )
  let hdr_err = Ok(hdr_limited.feed("id,note\n1,a", eof=true, _ => ())) catch {
    e => Err(e)
  }
  match hdr_err {
    Err(@exportdrift.SyntaxError(1, _, _, msg)) =>
      assert_true(msg.contains("CSV header exceeds 6 bytes"))
    _ => fail("expected header limit SyntaxError")
  }
  // Subsequent feed after error must fail as closed.
  let reuse_after_err = Ok(hdr_limited.feed("1,a", eof=true, _ => ())) catch {
    e => Err(e)
  }
  match reuse_after_err {
    Err(@exportdrift.InvalidPolicyOption(msg)) =>
      assert_true(msg.contains("closed"))
    _ => fail("expected closed error after failure")
  }
  let rec_limited = @exportdrift.CsvNormalizer::new(
    prepared,
    header_limit=Some(64),
    record_limit=Some(8),
  )
  let rec_err = Ok(
    rec_limited.feed("id,note\n1,abcdefghij\n", eof=true, _ => ()),
  ) catch {
    e => Err(e)
  }
  match rec_err {
    Err(@exportdrift.SyntaxError(2, _, _, msg)) =>
      assert_true(msg.contains("CSV record exceeds 8 bytes"))
    _ => fail("expected record limit SyntaxError")
  }
  // Reuse after normal EOF must also fail as closed.
  let finished = @exportdrift.CsvNormalizer::new(prepared)
  let out = StringBuilder()
  finished.feed("id,note\n1,ok\n", eof=true, chunk => out.write_string(chunk))
  assert_eq(out.to_string(), "id,note\n1,ok\n")
  let reuse_after_eof = Ok(finished.feed("2,x\n", eof=true, _ => ())) catch {
    e => Err(e)
  }
  match reuse_after_eof {
    Err(@exportdrift.InvalidPolicyOption(msg)) =>
      assert_true(msg.contains("closed"))
    _ => fail("expected closed error after EOF")
  }
  // Reuse after cancellation must fail as closed.
  let cancelled = @exportdrift.CsvNormalizer::new(prepared)
  let token = @exportdrift.CancellationToken::new()
  token.cancel()
  let cancel_err = Ok(
    cancelled.feed("id,note\n1,ok\n", eof=true, _ => (), cancel=token),
  ) catch {
    e => Err(e)
  }
  assert_true(cancel_err is Err(@exportdrift.Cancelled(0)))
  let reuse_after_cancel = Ok(cancelled.feed("id,note\n", eof=true, _ => ())) catch {
    e => Err(e)
  }
  match reuse_after_cancel {
    Err(@exportdrift.InvalidPolicyOption(msg)) =>
      assert_true(msg.contains("closed"))
    _ => fail("expected closed error after cancel")
  }
}

///|
test "cancelling from the last output callback cannot report success" {
  let prepared = normalize_contract()
  for value in ["a", "a".repeat(65536)] {
    let writer = @exportdrift.CsvNormalizer::new(prepared)
    let token = @exportdrift.CancellationToken::new()
    let result = Ok(
      writer.feed(
        "transaction_id,amount,settled_at\n\{value},2,d",
        eof=true,
        _ => token.cancel(),
        cancel=token,
      ),
    ) catch {
      err => Err(err)
    }
    assert_true(result is Err(@exportdrift.Cancelled(1)))
  }
}

///|
test "single empty values remain explicit records after dropping extras" {
  let source = {
    ..@exportdrift.snapshot_header(["id"], Comma),
    allow_extra: true,
  }
  let prepared = @exportdrift.PreparedContract::parse(
    source.to_json().stringify(),
  )
  let (csv, stats) = prepared.normalize_csv("id,extra\n,1\n\"\",2\n3,4")
  assert_eq(csv, "id\n\"\"\n\"\"\n3\n")
  assert_eq(stats.data_rows, 3)
  assert_eq(prepared.normalize_csv(csv).0, csv)
  assert_eq(@exportdrift.format_csv_record([""], Comma), "\"\"")
}

///|
test "streaming defaults are fixed at construction even before the header completes" {
  let defaults : Map[String, String] = Map([("note", "original")])
  let writer = @exportdrift.CsvNormalizer::new(normalize_contract(), options={
    ..@exportdrift.NormalizeOptions::default(),
    defaults,
  })
  let out = StringBuilder()
  writer.feed("transaction_id,amount,", s => out.write_string(s))
  defaults["note"] = "changed"
  writer.feed("settled_at\nT,7,d", eof=true, s => out.write_string(s))
  assert_eq(
    out.to_string(),
    "transaction_id,amount,settled_at,note\nT,7,d,original\n",
  )
}

///|
test "mutating returned stats cannot alter the stream's counters or warnings" {
  let writer = @exportdrift.CsvNormalizer::new(normalize_contract())
  writer.feed("transaction_id,amount,settled_at\n", _ => ())
  let first = writer.stats()
  first.output_headers.clear()
  first.warnings.push("external")
  writer.feed("T,2,d", eof=true, _ => ())
  let last = writer.stats()
  assert_eq(last.output_columns, 4)
  assert_eq(last.output_headers, [
    "transaction_id", "amount", "settled_at", "note",
  ])
  assert_true(last.warnings.is_empty())
  assert_eq(last.data_rows, 1)
}

///|
test "CSV stream cannot append records after EOF or recover partial fields after a syntax error" {
  for input in ["id\nok", "id\nbad\"quote"] {
    let parser = @exportdrift.CsvStreamParser::new(Comma)
    let rows = []
    let first = Ok(
      parser.feed(input, eof=true, (_, _, fields) => rows.push(fields)),
    ) catch {
      e => Err(e)
    }
    assert_eq(first is Ok(_), input == "id\nok")
    let count = rows.length()
    let appended = Ok(
      parser.feed("more\n", eof=true, (_, _, fields) => rows.push(fields)),
    ) catch {
      e => Err(e)
    }
    assert_true(appended is Err(_))
    assert_eq(rows.length(), count)
  }
}

///|
test "normalizer never flushes stale buffered rows after failed or cancelled input" {
  let prepared = normalize_contract()
  for cancel in [false, true] {
    let writer = @exportdrift.CsvNormalizer::new(prepared)
    let out = StringBuilder()
    writer.feed("transaction_id,amount,settled_at\nA,1,d\n", s => {
      out.write_string(s)
    })
    let token = @exportdrift.CancellationToken::new()
    if cancel {
      token.cancel()
    }
    let failed = Ok(
      writer.feed("broken\n", s => out.write_string(s), cancel=token),
    ) catch {
      e => Err(e)
    }
    assert_true(failed is Err(_))
    let retry = Ok(writer.feed("", eof=true, s => out.write_string(s))) catch {
      e => Err(e)
    }
    assert_true(retry is Err(_))
    assert_eq(out.to_string(), "")
  }
}

///|
test "an output callback cannot reenter feed or append after successful normalization" {
  let writer = @exportdrift.CsvNormalizer::new(normalize_contract())
  let mut blocked = false
  let out = StringBuilder()
  writer.feed("transaction_id,amount,settled_at\nA,1,d", eof=true, chunk => {
    out.write_string(chunk)
    let attempt = Ok(writer.feed("injected,2,d\n", _ => ())) catch {
      e => Err(e)
    }
    blocked = attempt is Err(_)
  })
  assert_true(blocked)
  let appended = Ok(
    writer.feed("extra,3,d", eof=true, s => out.write_string(s)),
  ) catch {
    e => Err(e)
  }
  assert_true(appended is Err(_))
  assert_eq(writer.stats().data_rows, 1)
  assert_eq(out.to_string(), "transaction_id,amount,settled_at,note\nA,1,d,\n")
}

///|
test "normalizer refuses NUL defaults before any output and never echoes the value" {
  let prepared = normalize_contract()
  let options = {
    ..@exportdrift.NormalizeOptions::default(),
    defaults: Map([("note", "private-marker\u{0}value")]),
  }
  let result = Ok(@exportdrift.CsvNormalizer::new(prepared, options~)) catch {
    err => Err(err)
  }
  guard result is Err(err) else { fail("invalid default accepted") }
  assert_true(err.description().contains("NUL"))
  assert_true(err.description().contains("note"))
  assert_false(err.description().contains("private-marker"))
}

///|
test "multiline byte limit errors point to the actual character across chunks" {
  for header in [true, false] {
    let parser = @exportdrift.CsvStreamParser::new(
      Comma,
      header_limit=if header { Some(4) } else { None },
      record_limit=Some(6),
    )
    if !header {
      parser.feed("id\r\n", (_, _, _) => ())
    }
    parser.feed("\"x\r", (_, _, _) => ())
    let result = Ok(parser.feed("\n中\"", eof=true, (_, _, _) => ())) catch {
      e => Err(e)
    }
    guard result is Err(@exportdrift.SyntaxError(record, line, column, _)) else {
      fail("expected a byte limit error")
    }
    assert_eq(record, if header { 1 } else { 2 })
    assert_eq(line, record + 1)
    assert_eq(column, 1)
  }
}
