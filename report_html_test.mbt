///|
test "Report::format_html escapes XSS/control characters and draws SVG mappings and conflicts" {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号","Payment ID"],"required":true},
    #|   {"name":"amount","aliases":["金额"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let prepared = @exportdrift.PreparedContract::parse_strict(schema)
  let contract = prepared.contract()

  // 1. Compatible with alias, reorder, extra XSS-like column name, newlines/tabs, and Bidi override.
  let evil_extra = "<script>alert('xss')</script>\"&\n\r\t\u{202E}col"
  let ok_header = ["金额", "交易编号", evil_extra]
  let ok_report = prepared.check_header(ok_header)
  let ok_html = ok_report.format_html(
    title="Check <Title> & \"Quotes\"",
    header=Some(ok_header),
    contract=Some(contract),
  )
  assert_true(ok_html.contains("<!doctype html>"))
  assert_true(ok_html.contains("COMPATIBLE"))
  assert_true(ok_html.contains("<svg "))
  assert_true(ok_html.contains("alias + reorder"))
  assert_true(ok_html.contains("opt (absent)"))
  assert_true(
    ok_html.contains("&lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt;"),
  )
  assert_true(ok_html.contains("\\n\\r\\t\\u202E"))
  assert_false(ok_html.contains("<script>alert("))

  // Also test pure reorder (non-alias) and fallback reconstruction when header/contract omitted.
  let pure_reord = prepared.check_header(["amount", "transaction_id"])
  assert_true(pure_reord.format_html().contains("reordered"))
  let minimal_html = ok_report.format_html()
  assert_true(minimal_html.contains("transaction_id"))
  assert_true(minimal_html.contains("COMPATIBLE"))

  // 2. Ambiguous conflict + missing required column + duplicate + blank + NUL.
  let bad_header = [
    "交易编号", "Payment ID", " ", "bad\u{0000}col", "dup", "dup",
  ]
  let bad_report = prepared.check_header(bad_header)
  let bad_html = bad_report.format_html(
    header=Some(bad_header),
    contract=Some(contract),
  )
  assert_true(bad_html.contains("DRIFT BLOCKED"))
  assert_true(bad_html.contains("CONFLICT (ambiguous)"))
  assert_true(bad_html.contains("MISSING"))
  assert_true(bad_html.contains("blank_header"))
  assert_true(bad_html.contains("nul_header"))
  assert_true(bad_html.contains("duplicate_header"))
  assert_true(bad_report.format_html().contains("AMBIGUOUS"))

  // 3. Empty header (shows MISSING canonical nodes when required cols exist; zero-node fallback on all-optional)
  // + strict diagnostics (zero match, min matched/ratio, delimiter, invisible, edge space).
  let empty_report = prepared.check_header([])
  assert_true(empty_report.format_html(header=Some([])).contains("MISSING"))
  let loose_schema =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":[],"required":false},{"name":"amt","aliases":[],"required":false}]}
  let loose_prep = @exportdrift.PreparedContract::parse_strict(loose_schema)
  let loose_empty = loose_prep.check_header([])
  assert_true(
    loose_empty.format_html(header=Some([])).contains("当前表头为空"),
  )
  let strict_pol : @exportdrift.CheckPolicy = {
    ..@exportdrift.CheckPolicy::strict(),
    min_matched_columns: Some(2),
    min_match_ratio: Some(0.9),
  }
  let strict_bad = loose_prep.check_header_with_policy(
    ["id;amt", "\u{200b}x", " padded "],
    strict_pol,
  )
  let strict_html = strict_bad.format_html(
    header=Some(["id;amt", "\u{200b}x", " padded "]),
  )
  assert_true(strict_html.contains("zero_matched_columns"))
  assert_true(strict_html.contains("min_matched_columns"))
  assert_true(strict_html.contains("min_match_ratio"))
  assert_true(strict_html.contains("suspected_delimiter_mismatch"))
  assert_true(strict_html.contains("invisible_char_header"))
  assert_true(strict_html.contains("edge_whitespace_header"))
  let closed_c =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id","aliases":[],"required":true}]}
  let closed_prep = @exportdrift.PreparedContract::parse_strict(closed_c)
  let blocked_extra = closed_prep.check_header(["id", "unwanted"])
  assert_true(blocked_extra.format_html().contains("当前禁止额外列"))

  // 4. Ultra-wide header (>48 cols) triggers SVG truncation banner + long label ellipsis.
  let wide_cols : Array[@exportdrift.Column] = []
  let wide_hdr : Array[String] = []
  for i = 0; i < 52; i = i + 1 {
    let cname = "very_long_canonical_column_name_number_\{i}"
    wide_cols.push({ name: cname, aliases: [], required: true, })
    wide_hdr.push(cname)
  }
  let wide_contract : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: wide_cols,
    allow_extra: false,
    enforce_order: true,
  }
  let wide_rep = @exportdrift.check_header(wide_contract, wide_hdr)
  let wide_html = wide_rep.format_html(
    header=Some(wide_hdr),
    contract=Some(wide_contract),
  )
  assert_true(wide_html.contains("超宽表头保护"))
  assert_true(wide_html.contains("…"))
  // Also cover fallback truncation when header/contract omitted.
  assert_true(wide_rep.format_html().contains("超宽表头保护"))
}

///|
test "BatchReport::format_html renders donut chart, scan errors, truncation, and all status banners" {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id","aliases":[],"required":true}]}
  let prepared = @exportdrift.PreparedContract::parse_strict(schema)

  // 1. All compatible.
  let ok_batch = prepared.check_batch(["a.csv"], _ => Header(["id"]))
  let ok_html = ok_batch.format_html()
  assert_true(ok_html.contains("ALL COMPATIBLE"))
  assert_true(ok_html.contains("100.0%"))

  // 2. Mixed failures + directory scan error (INCOMPLETE SCAN).
  let mix_batch = prepared.check_batch_with_options(
    ["ok.csv", "bad.csv", "parse.csv", "read.csv"],
    path => {
      match path {
        "ok.csv" => Header(["id"])
        "bad.csv" => Header(["wrong"])
        "parse.csv" => ParseFailure("unclosed quote")
        _ => ReadFailure("EACCES <secret>")
      }
    },
    scan_errors=[
      { path: "sub/<locked>", kind: "directory_read_error", error: "EACCES", },
    ],
  )
  let mix_html = mix_batch.format_html()
  assert_true(mix_html.contains("INCOMPLETE SCAN"))
  assert_true(mix_html.contains("25.0%"))
  assert_true(mix_html.contains("1/4 兼容"))
  assert_true(mix_html.contains("巡检范围不完整"))
  assert_true(mix_html.contains("目录故障单独统计"))
  let only_dir = prepared
    .check_batch_with_options([], _ => Header(["id"]), scan_errors=[
      { path: "locked", kind: "directory_read_error", error: "EACCES", },
    ])
    .format_html()
  assert_true(only_dir.contains("暂无数据"))
  assert_false(only_dir.contains("0/0 兼容"))
  assert_true(only_dir.contains("目录扫描故障"))
  assert_true(mix_html.contains("目录扫描故障"))
  assert_true(mix_html.contains("sub/&lt;locked&gt;"))
  assert_true(mix_html.contains("EACCES &lt;secret&gt;"))
  assert_true(mix_html.contains("data-filter-box=\"batch\""))

  // 3. Failure without scan_errors (FAILURES FOUND).
  let fail_batch = prepared.check_batch(["bad.csv"], _ => Header(["wrong"]))
  assert_true(fail_batch.format_html().contains("FAILURES FOUND"))

  // 4. Empty-blocked batch.
  let empty_batch = prepared.check_batch_with_options([], _ => Header(["id"]), options={
    fail_on_empty: true,
    mode: "full",
  })
  let empty_html = empty_batch.format_html()
  assert_true(empty_html.contains("EMPTY BLOCKED"))
  assert_true(empty_html.contains("暂无数据"))
  assert_true(empty_html.contains("本次巡检未包含已处理文件"))

  // 5. Cancelled batch.
  let token = @exportdrift.CancellationToken::new()
  token.cancel()
  let cancel_batch = prepared.check_batch(
    ["a.csv"],
    _ => Header(["id"]),
    cancel=token,
  )
  assert_true(cancel_batch.format_html().contains("CANCELLED"))

  // 6. Large batch (>500 rows) prioritizes failing rows and displays truncation notice.
  let many : Array[String] = []
  for i = 0; i < 505; i = i + 1 {
    many.push("f_\{i}.csv")
  }
  let big_batch = prepared.check_batch(many, path => {
    if path == "f_504.csv" {
      Header(["wrong"])
    } else {
      Header(["id"])
    }
  })
  let big_html = big_batch.format_html()
  assert_true(big_html.contains("f_504.csv"))
  assert_true(big_html.contains("限制渲染前 500 / 505"))
}

///|
test "ContractDiff::format_html, BindingDiff::format_html, and render_demo_html cover all visual states" {
  let c1 =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":["k1"],"required":true},
    #|   {"name":"old_col","aliases":[],"required":true}
    #| ]}
  let c2 =
    #|{"version":1,"delimiter":"semicolon","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":["k1","k2"],"required":false},
    #|   {"name":"new_col","aliases":[],"required":false}
    #| ]}

  // Identical contracts -> COMPATIBLE + empty diff note.
  let same_diff = @exportdrift.diff_contract_json(c1, c1)
  let same_html = same_diff.format_html()
  assert_true(same_html.contains("COMPATIBLE"))
  assert_true(same_html.contains("无任何差异"))

  // Breaking + ManualReview + Compatible mixed diff.
  let mixed_diff = @exportdrift.diff_contract_json(c1, c2)
  let mixed_html = mixed_diff.format_html()
  assert_true(mixed_html.contains("BREAKING"))
  assert_true(mixed_html.contains("用新契约检查旧文件"))
  assert_true(mixed_html.contains("查看原始诊断与建议"))
  let reverse = @exportdrift.diff_contract_json(
    c1,
    c2,
    direction=DownstreamConsumer,
  )
  assert_true(reverse.format_html().contains("用旧契约检查新文件"))
  let cases : Array[(@exportdrift.ChangeKind, String)] = [
    (DelimiterChanged, "分隔符"),
    (AllowExtraChanged, "额外列"),
    (EnforceOrderChanged, "列顺序"),
    (FieldAdded, "新增字段"),
    (FieldRemoved, "移除字段"),
    (FieldRenamed, "规范字段改名"),
    (RenameCandidate, "疑似字段改名"),
    (FieldOrderChanged, "字段顺序改变"),
    (RequiredChanged, "必填要求"),
    (AliasAdded, "新增别名「&lt;x&gt;」"),
    (AliasRemoved, "移除字段别名"),
    (AliasReassigned, "改指其他字段"),
  ]
  for item in cases {
    let (kind, expected) = item
    let ch = {
      ..mixed_diff.changes[0],
      kind,
      new_value: Some("<x>"),
      detail: "<raw>",
      migration: "<hint>",
    }
    let sample = { ..mixed_diff, changes: [ch], }.format_html()
    assert_true(sample.contains(expected))
    assert_true(sample.contains("&lt;raw&gt;"))
    assert_true(sample.contains("&lt;hint&gt;"))
    assert_false(sample.contains("<x>"))
  }
  assert_true(mixed_html.contains("影响级别分布（SVG）"))
  assert_true(mixed_html.contains("data-sev=\"breaking\""))
  assert_true(mixed_html.contains("data-sev=\"manual_review\""))
  assert_true(mixed_html.contains("data-sev=\"compatible\""))

  // ManualReview-only diff.
  let c_rev =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":["k1","k2"],"required":true},
    #|   {"name":"old_col","aliases":[],"required":true}
    #| ]}
  let rev_diff = @exportdrift.diff_contract_json(c1, c_rev)
  assert_true(rev_diff.format_html().contains("MANUAL REVIEW"))

  // BindingDiff: identical, backward-only, backward-breaking with column shift, and breaks-backward-only.
  let p1 = @exportdrift.PreparedContract::parse_strict(c1)
  let p2 = @exportdrift.PreparedContract::parse_strict(c2)
  assert_true(p1.diff(p1).format_html().contains("BIDIRECTIONAL OK"))
  assert_true(p1.diff(p2).format_html().contains("BACKWARD BREAKING"))
  let c_order_a =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"a","aliases":["a1"],"required":true},{"name":"b","aliases":[],"required":true}]}
  let c_order_b =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"b","aliases":[],"required":true},{"name":"a","aliases":[],"required":true}]}
  let pa = @exportdrift.PreparedContract::parse_strict(c_order_a)
  let pb = @exportdrift.PreparedContract::parse_strict(c_order_b)
  let shift_html = pa.diff(pb).format_html()
  assert_true(shift_html.contains("向后不兼容"))
  assert_true(shift_html.contains("列 1 → 2"))
  let c_closed =
    #|{"version":1,"delimiter":"comma","allow_extra":false,"enforce_order":true,
    #| "columns":[{"name":"id","aliases":[],"required":true}]}
  let c_relaxed =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[{"name":"id","aliases":["k1"],"required":false}]}
  let p_closed = @exportdrift.PreparedContract::parse_strict(c_closed)
  let p_relaxed = @exportdrift.PreparedContract::parse_strict(c_relaxed)
  let back_only_html = p_closed.diff(p_relaxed).format_html()
  assert_true(back_only_html.contains("BACKWARD ONLY"))
  assert_true(back_only_html.contains("向前不兼容"))

  // Full interactive demo HTML computed live by core engine.
  let demo = @exportdrift.render_demo_html(title="Live <Demo>")
  assert_true(demo.contains("<!doctype html>"))
  assert_true(demo.contains("Live &lt;Demo&gt;"))
  assert_true(demo.contains("tab-check"))
  assert_true(demo.contains("tab-batch"))
  assert_true(demo.contains("tab-diff"))
  assert_true(demo.contains("40.0%"))
  assert_true(demo.contains("2/5 兼容"))
  assert_true(demo.contains("「transaction_id」新增别名「order_id」"))
  assert_true(demo.contains("tab-norm"))
  assert_true(demo.contains("CONFLICT (ambiguous)"))
  assert_true(demo.contains("2026-12/restricted"))
  assert_true(demo.contains("transaction_id"))
  assert_true(demo.contains("N/A"))
  assert_false(demo.contains("http://"))
  assert_false(demo.contains("https://"))
}
