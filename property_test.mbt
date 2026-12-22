///|
/// Deterministic LCG for reproducible property tests across JS and Wasm GC.
priv struct PropRng {
  mut state : UInt32
}

///|
fn PropRng::new(seed : UInt32) -> PropRng {
  { state: seed, }
}

///|
fn PropRng::next_range(self : PropRng, bound : Int32) -> Int32 {
  self.state = self.state * 1664525U + 1013904223U
  (self.state % bound.reinterpret_as_uint()).reinterpret_as_int()
}

///|
/// Split a string into deterministic random-sized character chunks in [1, max_chars].
fn split_random_chunks(
  text : String,
  rng : PropRng,
  max_chars : Int32,
) -> Array[String] {
  let chars = text.to_array()
  let out : Array[String] = []
  let mut i = 0
  while i < chars.length() {
    let step = rng.next_range(max_chars) + 1
    let end = if i + step < chars.length() { i + step } else { chars.length() }
    let buf = StringBuilder()
    for j = i; j < end; j = j + 1 {
      buf.write_char(chars[j])
    }
    out.push(buf.to_string())
    i = end
  }
  out
}

///|
test "property: random 1..17 char chunking matches whole-input streaming parse, normalize, and reorder" {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":["编号"],"required":true},
    #|   {"name":"amount","aliases":["金额"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let prepared = @exportdrift.PreparedContract::parse_strict(schema)
  // Include BOM, 1/2/3/4-byte UTF-8 (ASCII, é, 中, 🧾), multiline quotes, escaped quotes, CRLF, extra column.
  let base_csv = "\u{feff}\"金额\",编号,备注,Extra\r\n" +
    "\"12,34\",P-é-01,\"line1\r\n\"\"quoted\"\" 中🧾\",ok\r\n" +
    "56.78,P-02,\"\",extra2\r\n"
  let norm_opts : @exportdrift.NormalizeOptions = {
    extra_columns: Keep,
    output_delimiter: Some(Semicolon),
    defaults: Map([("note", "N/A")]),
    line_ending: Lf,
    write_bom: false,
  }
  let (expected_norm, expected_stats) = prepared.normalize_csv(
    base_csv,
    options=norm_opts,
  )
  let expected_reorder = prepared.reorder_csv(base_csv)
  // Also verify reorder idempotence: reorder(reorder(csv)) == reorder(csv).
  assert_eq(prepared.reorder_csv(expected_reorder), expected_reorder)

  let rng = PropRng::new(20261222U)
  for _trial = 0; _trial < 16; _trial = _trial + 1 {
    let chunks = split_random_chunks(base_csv, rng, 17)
    let normalizer = @exportdrift.CsvNormalizer::new(
      prepared,
      options=norm_opts,
    )
    let norm_buf = StringBuilder()
    for i = 0; i < chunks.length(); i = i + 1 {
      normalizer.feed(chunks[i], eof=i + 1 == chunks.length(), part => {
        norm_buf.write_string(part)
      })
    }
    assert_eq(norm_buf.to_string(), expected_norm)
    assert_eq(normalizer.stats(), expected_stats)

    let reorderer = prepared.reorderer()
    let reord_buf = StringBuilder()
    for i = 0; i < chunks.length(); i = i + 1 {
      reord_buf.write_string(
        reorderer.feed(chunks[i], eof=i + 1 == chunks.length()),
      )
    }
    assert_eq(reord_buf.to_string(), expected_reorder)
  }

  // Verify normalized output always passes strict check against target contract.
  let target_schema =
    #|{"version":1,"delimiter":"semicolon","allow_extra":true,"enforce_order":true,
    #| "columns":[
    #|   {"name":"id","aliases":[],"required":true},
    #|   {"name":"amount","aliases":[],"required":true},
    #|   {"name":"note","aliases":[],"required":false}
    #| ]}
  let target_prepared = @exportdrift.PreparedContract::parse_strict(
    target_schema,
  )
  let recheck = target_prepared.check_csv_with_policy(
    expected_norm,
    @exportdrift.CheckPolicy::strict(),
  )
  assert_true(recheck.compatible)
  assert_eq(recheck.mapping.map(b => b.name), ["id", "amount", "note"])
  assert_eq(recheck.mapping.map(b => b.index), [0, 1, 2])
}

///|
test "property: streaming normalizer auto-flushes over 64 KiB and rejects empty header / NUL / mid-stream cancel" {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id","aliases":[],"required":true},{"name":"val","aliases":[],"required":true}]}
  let prepared = @exportdrift.PreparedContract::parse(schema)
  // Trigger intermediate >= 65536-char buffer flush across many rows.
  let big = StringBuilder()
  big.write_string("id,val\n")
  let payload = "x".repeat(200)
  for i = 0; i < 400; i = i + 1 {
    big.write_string("\{i},\{payload}\n")
  }
  let mut flush_calls = 0
  let total_out = StringBuilder()
  let norm = @exportdrift.CsvNormalizer::new(prepared)
  norm.feed(big.to_string(), eof=true, part => {
    flush_calls += 1
    total_out.write_string(part)
  })
  assert_true(flush_calls >= 2)
  assert_eq(norm.stats().data_rows, 400)

  // Empty first line triggers empty CSV header SyntaxError; stray blank CRLF line triggers RowWidthMismatch.
  let empty_first = Ok(prepared.normalize_csv("\n1,2\n")) catch { e => Err(e) }
  assert_true(empty_first is Err(@exportdrift.SyntaxError(1, 1, 1, _)))
  let stray_blank = Ok(prepared.normalize_csv("id,val\r\n\r\n1,2\r\n")) catch {
    e => Err(e)
  }
  assert_true(stray_blank is Err(@exportdrift.RowWidthMismatch(2, 2, 2, 1)))
  let nul_err = Ok(prepared.normalize_csv("id,val\n1,a\u{0000}b\n")) catch {
    e => Err(e)
  }
  assert_true(nul_err is Err(@exportdrift.SyntaxError(2, 2, 4, _)))

  // Mid-record cancellation inside parser callback + description text.
  let token = @exportdrift.CancellationToken::new()
  let mut seen_chunks = 0
  let mid_norm = @exportdrift.CsvNormalizer::new(prepared)
  let mid_err = Ok(
    mid_norm.feed(
      "id,val\n1,a\n2,b\n",
      eof=false,
      _ => seen_chunks += 1,
      cancel=token,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(mid_err is Ok(_))
  assert_eq(seen_chunks, 0)
  token.cancel()
  let cancel_res = Ok(mid_norm.feed("3,c\n", eof=true, _ => (), cancel=token)) catch {
    e => Err(e)
  }
  match cancel_res {
    Err(@exportdrift.Cancelled(2) as err) =>
      assert_true(err.description().contains("after 2 data row(s)"))
    _ => fail("expected Cancelled(2)")
  }
}

///|
test "property: contract round-trip stability, fingerprint determinism, and strict audit diagnostics" {
  let delimiters : Array[String] = ["comma", "semicolon", "tab"]
  for delim in delimiters {
    for allow_extra in [false, true] {
      for enforce_order in [false, true] {
        let contract : @exportdrift.Contract = {
          version: 1,
          delimiter: delim,
          columns: [
            { name: "id", aliases: ["编号"], required: true, },
            { name: "amount", aliases: ["金额"], required: false, },
          ],
          allow_extra,
          enforce_order,
        }
        let encoded = contract.to_json().stringify()
        let parsed = @exportdrift.parse_contract_with_options(
          encoded,
          @exportdrift.ContractParseOptions::strict(),
        )
        assert_eq(parsed, contract)
        let p1 = @exportdrift.PreparedContract::parse_strict(encoded)
        let p2 = @exportdrift.PreparedContract::parse(
          parsed.to_json().stringify(),
        )
        assert_eq(p1.fingerprint(), p2.fingerprint())
        let rep = @exportdrift.check_header_with_policy(
          contract,
          ["编号", "金额"],
          @exportdrift.CheckPolicy::strict(),
        )
        assert_true(rep.compatible)
      }
    }
  }
  // Tab contract checked against comma-separated single header triggers delimiter mismatch under strict policy.
  let tab_schema =
    #|{"version":1,"delimiter":"tab","allow_extra":true,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[],"required":false},{"name":"amount","aliases":[],"required":false}]}
  let tab_prep = @exportdrift.PreparedContract::parse_strict(tab_schema)
  let mismatch_rep = tab_prep.check_csv_with_policy(
    "id,amount\n1,2\n",
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(mismatch_rep.compatible)
  assert_true(
    mismatch_rep.issues.any(i => i.code == "suspected_delimiter_mismatch"),
  )

  // Audit catches normalized key typo, edge whitespace, and invisible chars in canonical names.
  let dirty_schema =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"allow-extra":true,"enforce_order":false,
    #| "columns":[{"name":" id ","aliases":["\u200bkey"],"required":true}]}
  let audit = @exportdrift.audit_contract_json(dirty_schema)
  assert_true(audit.any(d => d.code == "contract_field_typo"))
  assert_true(audit.any(d => d.code == "edge_whitespace_in_contract"))
  assert_true(audit.any(d => d.code == "invisible_char_in_contract"))

  // PolicyError::description & invalid version audit branch.
  let invalid_pol : @exportdrift.CheckPolicy = {
    ..@exportdrift.CheckPolicy::default(),
    min_matched_columns: Some(-2),
  }
  let pol_err = Ok(invalid_pol.validate()) catch { e => Err(e) }
  match pol_err {
    Err(err) => assert_true(err.description().contains("min_matched_columns"))
    Ok(_) => fail("expected PolicyError")
  }
  let bad_ver = Ok(
    @exportdrift.parse_contract_strict(
      "{\"version\":2,\"delimiter\":\"comma\",\"columns\":[],\"allow_extra\":false,\"enforce_order\":true}",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_ver is Err(_))
}

///|
test "property: diff candidate heuristics, labels, batch recheck, and retry report error validation" {
  // Single positional swap and multi-column same-position/required rename candidates + ChangeKind labels.
  let old_single =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"alpha","aliases":[],"required":true},{"name":"beta","aliases":[],"required":true}]}
  let new_single =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"zzzz","aliases":[],"required":true},{"name":"beta","aliases":[],"required":false}]}
  let d1 = @exportdrift.diff_contract_json(old_single, new_single)
  assert_true(d1.changes.any(c => c.kind == RenameCandidate))
  assert_true(d1.changes.any(c => c.kind.label() == "required_changed"))
  let old_order =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"a","aliases":["x"],"required":true},{"name":"b","aliases":[],"required":true}]}
  let new_order =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"b","aliases":[],"required":true},{"name":"a","aliases":[],"required":true}]}
  let d2 = @exportdrift.diff_contract_json(old_order, new_order)
  assert_true(d2.changes.any(c => c.kind.label() == "field_order_changed"))
  assert_true(d2.changes.any(c => c.kind.label() == "alias_removed"))
  let old_multi =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":false,
    #| "columns":[{"name":"foo","aliases":[],"required":true},{"name":"bar","aliases":[],"required":false}]}
  let new_multi =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":false,
    #| "columns":[{"name":"qwx","aliases":[],"required":true},{"name":"zyv","aliases":[],"required":false}]}
  let d3 = @exportdrift.diff_contract_json(old_multi, new_multi)
  assert_true(
    d3.changes.any(c => {
      c.kind == RenameCandidate && c.detail.contains("position")
    }),
  )

  // Batch recheck_failed_with_policy + scan_errors lexicographical sorting + RetryReportError::description.
  let prep = @exportdrift.PreparedContract::parse(old_single)
  let initial = prep.check_batch_with_options(
    ["a.csv", "b.csv"],
    path => {
      if path == "a.csv" {
        Csv("alpha,beta\n1,2")
      } else {
        Header(["only"])
      }
    },
    scan_errors=[
      { path: "z/sub", kind: "directory_read_error", error: "EACCES", },
      { path: "a/sub", kind: "directory_read_error", error: "EACCES", },
      { path: "a/sub2", kind: "directory_read_error", error: "EACCES", },
    ],
  )
  assert_eq(initial.failed_directories(), ["a/sub", "a/sub2", "z/sub"])
  let retried = prep.recheck_failed_with_policy(
    initial,
    _ => Header(["alpha", "beta"]),
    @exportdrift.CheckPolicy::strict(),
  )
  // Previous scan_errors stay preserved so retry never falsely claims full compatibility.
  assert_eq(retried.summary.compatible, 1)
  assert_false(retried.all_compatible())
  // A clean retry with no scan_errors becomes all_compatible once failed files pass.
  let clean_init = prep.check_batch_with_options(["a.csv", "b.csv"], path => {
    if path == "a.csv" {
      Csv("alpha,beta\n1,2")
    } else {
      Header(["only"])
    }
  })
  let clean_retried = prep.recheck_failed_with_policy(
    clean_init,
    _ => Header(["alpha", "beta"]),
    @exportdrift.CheckPolicy::strict(),
  )
  assert_true(clean_retried.all_compatible())
  // Empty batch format_text without explicit empty_reason fallback + filter leading slash / exclude_paths.
  let empty_rep = prep.check_batch_with_options(
    ["/dir/file.csv"],
    _ => Csv("alpha,beta\n1,2"),
    filter={
      ..@exportdrift.BatchFilter::default(),
      exclude_paths: ["dir/*.csv"],
    },
    options={ fail_on_empty: true, mode: "full", },
  )
  assert_false(empty_rep.all_compatible())
  assert_true(empty_rep.format_text().contains("all_filtered_out"))
  assert_eq(@exportdrift.normalize_batch_path("/a/b.csv"), "a/b.csv")
  assert_false(@exportdrift.BatchFilter::default().matches_path(""))

  // Retry report validation error paths & BOM extract_failed_paths.
  let malformed_reports = [
    "{\"summary\":{\"total_discovered\":-1,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[]}",
    "{\"summary\":{\"total_discovered\":\"x\",\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[]}",
    "{\"summary\":{\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[]}",
    "{\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":\"no\",\"complete\":true},\"results\":[]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":1,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":\"bad\",\"results\":[]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":1,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[123],\"results\":[]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":1,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[{\"error\":\"EACCES\"}],\"results\":[]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":1,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[{\"path\":\".\"}],\"results\":[]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[123]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"status\":\"Incompatible\"}]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"a.csv\"}]}",
    "{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"C:/abs.csv\",\"status\":\"Incompatible\"}]}",
    "{\"report_version\":2,\"summary\":{\"total_discovered\":0,\"total_selected\":0,\"processed\":0,\"compatible\":0,\"incompatible\":0,\"parse_errors\":0,\"read_errors\":0,\"scan_errors\":1,\"cancelled\":false,\"finished\":true,\"scan_complete\":false,\"complete\":false},\"scan_errors\":[{\"path\":\".\",\"kind\":\"root_read_error\",\"error\":\"EACCES\"}],\"results\":[],\"metadata\":\"bad\"}",
  ]
  for raw in malformed_reports {
    let res = Ok(@exportdrift.parse_retry_report(raw, prep)) catch {
      e => Err(e)
    }
    match res {
      Err(err) => assert_false(err.description().is_empty())
      Ok(_) => fail("expected InvalidRetryReport for \{raw}")
    }
  }
  assert_eq(
    @exportdrift.validate_report_relative_path(".", allow_root_dot=true),
    ".",
  )
  let bom_extract = "\u{feff}{\"summary\":{\"total_discovered\":1,\"total_selected\":1,\"processed\":1,\"compatible\":0,\"incompatible\":1,\"parse_errors\":0,\"read_errors\":0,\"cancelled\":false,\"complete\":true},\"results\":[{\"path\":\"bad.csv\",\"status\":\"Incompatible\"}]}"
  assert_eq(@exportdrift.extract_failed_paths(bom_extract), ["bad.csv"])
}
