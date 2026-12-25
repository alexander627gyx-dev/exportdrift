///|
fn loose_optional_contract() -> @exportdrift.PreparedContract raise {
  let json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号"],"required":false},
    #|   {"name":"amount","aliases":["金额"],"required":false},
    #|   {"name":"settled_at","aliases":["入账日期"],"required":false},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  @exportdrift.PreparedContract::parse(json)
}

///|
test "zero-match false pass on all-optional open contracts is flagged leniently and blocked strictly" {
  let prepared = loose_optional_contract()
  let unrelated = ["foo", "bar", "baz"]

  // Backward-compatible lenient check keeps compatible=true but emits explicit zero_matched_columns diagnostic.
  let lenient = prepared.check_header(unrelated)
  assert_true(lenient.compatible)
  assert_true(
    lenient.issues.any(fn(i) { i.code == "zero_matched_columns" && !i.blocking }),
  )

  // Strict policy blocks unrelated headers from passing.
  let strict = prepared.check_header_with_policy(
    unrelated,
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(strict.compatible)
  assert_true(
    strict.issues.any(fn(i) { i.code == "zero_matched_columns" && i.blocking }),
  )

  // Explicit opt-out on strict policy honors allow_zero_matches=true for legacy workflows.
  let custom = prepared.check_header_with_policy(unrelated, {
    ..@exportdrift.CheckPolicy::strict(),
    allow_zero_matches: true,
  })
  assert_true(custom.compatible)
}

///|
test "min_matched_columns and min_match_ratio enforce coverage thresholds and reject invalid bounds" {
  let prepared = loose_optional_contract()
  let two_matches = ["transaction_id", "金额", "extra"]

  let ok_count = prepared.check_header_with_policy(two_matches, {
    ..@exportdrift.CheckPolicy::default(),
    min_matched_columns: Some(2),
  })
  assert_true(ok_count.compatible)

  let low_count = prepared.check_header_with_policy(two_matches, {
    ..@exportdrift.CheckPolicy::default(),
    min_matched_columns: Some(3),
  })
  assert_false(low_count.compatible)
  assert_true(
    low_count.issues.any(fn(i) { i.code == "min_matched_columns" && i.blocking }),
  )

  // 2 / 4 = 0.5 passes 0.50 and fails 0.75.
  let ok_ratio = prepared.check_header_with_policy(two_matches, {
    ..@exportdrift.CheckPolicy::default(),
    min_match_ratio: Some(0.5),
  })
  assert_true(ok_ratio.compatible)

  let low_ratio = prepared.check_header_with_policy(two_matches, {
    ..@exportdrift.CheckPolicy::default(),
    min_match_ratio: Some(0.75),
  })
  assert_false(low_ratio.compatible)
  assert_true(
    low_ratio.issues.any(fn(i) { i.code == "min_match_ratio" && i.blocking }),
  )

  // Invalid bounds raise PolicyError immediately.
  let bad_count = Ok(
    prepared.check_header_with_policy(two_matches, {
      ..@exportdrift.CheckPolicy::default(),
      min_matched_columns: Some(-1),
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_count is Err(@exportdrift.InvalidPolicy(_)))

  let bad_ratio = Ok(
    prepared.check_header_with_policy(two_matches, {
      ..@exportdrift.CheckPolicy::default(),
      min_match_ratio: Some(1.5),
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad_ratio is Err(@exportdrift.InvalidPolicy(_)))
}

///|
test "JSON contract unknown fields and typos are caught instead of silently ignored" {
  let base =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[],"required":true}]}

  // Likely typos are rejected even under default parse_contract so misconfigurations never slip through.
  let root_typo = base.replace(
    old="\"allow_extra\":true",
    new="\"allow_extra\":true,\"allow_extras\":false",
  )
  let root_err = Ok(@exportdrift.parse_contract(root_typo)) catch {
    e => Err(e)
  }
  match root_err {
    Err(@exportdrift.InvalidContract(msg)) => {
      assert_true(msg.contains("/allow_extras"))
      assert_true(msg.contains("did you mean \"allow_extra\""))
    }
    _ => fail("expected typo rejection for allow_extras")
  }

  let col_typo = base.replace(
    old="\"required\":true",
    new="\"required\":true,\"requred\":false",
  )
  let col_err = Ok(@exportdrift.parse_contract(col_typo)) catch { e => Err(e) }
  match col_err {
    Err(@exportdrift.InvalidContract(msg)) => {
      assert_true(msg.contains("/columns/0/requred"))
      assert_true(msg.contains("did you mean \"required\""))
    }
    _ => fail("expected typo rejection for requred")
  }

  // Non-typo metadata (like "description") stays backward-compatible in default mode,
  // but is rejected by parse_contract_strict and reported by audit_contract_json.
  let with_meta = base.replace(old="{", new="{\"description\":\"monthly\",")
  assert_eq(@exportdrift.parse_contract(with_meta).version, 1)
  let strict_meta = Ok(@exportdrift.parse_contract_strict(with_meta)) catch {
    e => Err(e)
  }
  assert_true(strict_meta is Err(@exportdrift.InvalidContract(_)))

  let diags = @exportdrift.audit_contract_json(with_meta)
  assert_true(
    diags.any(fn(d) {
      d.code == "unknown_contract_field" && d.pointer == "/description"
    }),
  )
}

///|
test "strict mode detects suspected delimiter mismatch, invisible chars, and edge whitespace" {
  let prepared = loose_optional_contract()

  // Semicolon-separated CSV checked under comma contract parses as a single column.
  let semi_csv = "transaction_id;amount;settled_at\nP1;10;2026-12-01\n"
  let strict_delim = prepared.check_csv_with_policy(
    semi_csv,
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(strict_delim.compatible)
  assert_true(
    strict_delim.issues.any(fn(i) {
      i.code == "suspected_delimiter_mismatch" &&
      i.name == "semicolon" &&
      i.blocking
    }),
  )

  // Zero-width space in an unmatched header column is blocked in strict mode.
  let zwsp = prepared.check_header_with_policy(
    ["transaction_id", "amount\u{200b}"],
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(zwsp.compatible)
  assert_true(
    zwsp.issues.any(fn(i) { i.code == "invisible_char_header" && i.blocking }),
  )

  // Leading/trailing whitespace hiding an otherwise valid column name is blocked in strict mode.
  let spaced = prepared.check_header_with_policy(
    ["transaction_id", " amount "],
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(spaced.compatible)
  assert_true(
    spaced.issues.any(fn(i) { i.code == "edge_whitespace_header" && i.blocking }),
  )

  // Strict contract parsing also rejects invisible or edge-whitespace names inside the contract.
  let bad_contract =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id\u200b","aliases":[],"required":true}]}
  let strict_c = Ok(@exportdrift.parse_contract_strict(bad_contract)) catch {
    e => Err(e)
  }
  assert_true(strict_c is Err(@exportdrift.InvalidContract(_)))
}

///|
test "batch and normalize enforce the exact same CheckPolicy semantics as single checks" {
  let prepared = loose_optional_contract()
  let policy = @exportdrift.CheckPolicy::strict()

  let batch = prepared.check_batch_with_policy(
    ["good.csv", "zero.csv", "wrong-delim.csv"],
    fn(path) {
      match path {
        "good.csv" => Csv("transaction_id,amount\n1,2")
        "zero.csv" => Csv("foo,bar\n1,2")
        _ => Csv("transaction_id;amount\n1;2")
      }
    },
    policy,
  )
  assert_false(batch.all_compatible())
  assert_eq(batch.summary.compatible, 1)
  assert_eq(batch.summary.incompatible, 2)

  let norm_err = Ok(prepared.normalize_csv("foo,bar\n1,2\n", policy~)) catch {
    e => Err(e)
  }
  assert_true(norm_err is Err(@exportdrift.IncompatibleHeader(_)))
}

///|
test "policy checks tab/comma delimiter mismatches, strict contract edge-whitespace, and audit diagnostics" {
  // Semicolon contract receiving comma-delimited CSV triggers suspected_delimiter_mismatch for comma.
  let semi_json =
    #|{"version":1,"delimiter":"semicolon","allow_extra":true,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[],"required":false},{"name":"amount","aliases":[],"required":false}]}
  let semi_c = @exportdrift.PreparedContract::parse(semi_json)
  let comma_rep = semi_c.check_csv_with_policy(
    "id,amount\n1,2\n",
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(comma_rep.compatible)
  assert_true(
    comma_rep.issues.any(fn(i) {
      i.code == "suspected_delimiter_mismatch" && i.name == "comma"
    }),
  )
  // Comma contract receiving tab-delimited CSV triggers suspected_delimiter_mismatch for tab.
  let comma_c = loose_optional_contract()
  let tab_rep = comma_c.check_csv_with_policy(
    "transaction_id\tamount\tsettled_at\n1\t2\t3\n",
    @exportdrift.CheckPolicy::strict(),
  )
  assert_false(tab_rep.compatible)
  assert_true(
    tab_rep.issues.any(fn(i) {
      i.code == "suspected_delimiter_mismatch" && i.name == "tab"
    }),
  )
  // Strict contract rejects edge-whitespace aliases and invisible chars in aliases.
  let ws_alias =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[" id "],"required":true}]}
  assert_true(
    (Ok(@exportdrift.parse_contract_strict(ws_alias)) catch { e => Err(e) })
    is Err(@exportdrift.InvalidContract(_)),
  )
  let audit_ws = @exportdrift.audit_contract_json(ws_alias)
  assert_true(audit_ws.any(fn(d) { d.code == "edge_whitespace_in_contract" }))
  // audit_contract_json flags column-level typos and malformed JSON raises error.
  let col_unknown =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[],"required":true,"owner":"ops"}]}
  let audit_col = @exportdrift.audit_contract_json(col_unknown)
  assert_true(
    audit_col.any(fn(d) {
      d.code == "unknown_contract_field" && d.pointer == "/columns/0/owner"
    }),
  )
  assert_true(
    (Ok(@exportdrift.audit_contract_json("{bad")) catch { e => Err(e) })
    is Err(_),
  )
  // NaN ratio raises InvalidPolicy.
  assert_true(
    (Ok(
      comma_c.check_header_with_policy(["transaction_id"], {
        ..@exportdrift.CheckPolicy::default(),
        min_match_ratio: Some(0.0 / 0.0),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@exportdrift.InvalidPolicy(_)),
  )
}

///|
test "a minimum ratio never silently admits a smaller match fraction" {
  let prepared = loose_optional_contract()
  for
    (names, limit) in [
      (["other"], 1.0e-13),
      (["amount", "note"], 0.5000000000001),
    ] {
    let report = prepared.check_header_with_policy(names, {
      ..@exportdrift.CheckPolicy::default(),
      min_match_ratio: Some(limit),
    })
    assert_false(report.compatible)
    assert_true(
      report.issues.any(i => i.code == "min_match_ratio" && i.blocking),
    )
  }
}

///|
test "JSON ratio boundaries use the original decimal digits on both targets" {
  for raw in ["0", "0.000e+40", "-0.0"] {
    assert_eq(@exportdrift.CheckPolicy::parse_match_ratio(raw), 0.0)
  }
  for raw in ["1", "10.0E-1", "0.0100e2"] {
    assert_eq(@exportdrift.CheckPolicy::parse_match_ratio(raw), 1.0)
  }
  for raw in ["1.0000000000000001", "1e-9999", "-1e-9999", "null", "\"0.1\""] {
    let result = Ok(@exportdrift.CheckPolicy::parse_match_ratio(raw)) catch {
      e => Err(e)
    }
    assert_true(result is Err(@exportdrift.InvalidPolicy(_)), msg=raw)
  }
}
