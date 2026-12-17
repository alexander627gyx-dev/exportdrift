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
