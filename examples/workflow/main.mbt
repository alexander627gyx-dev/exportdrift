///|
// End-to-end SDK workflow demonstrating strict policy validation, batch failure
// isolation, contract diff (directional + bidirectional bindings), streaming
// normalization with defaults, and lossless column reordering.
fn run_workflow() -> Array[String] raise {
  let v1_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号"],"required":true},
    #|   {"name":"amount","aliases":["金额"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let v2_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号","order_id"],"required":true},
    #|   {"name":"amount","aliases":["金额"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let v1 = @drift.PreparedContract::parse_strict(v1_json)
  let v2 = @drift.PreparedContract::parse_strict(v2_json)
  let strict_policy : @drift.CheckPolicy = {
    ..@drift.CheckPolicy::strict(),
    min_matched_columns: Some(2),
  }
  let strict_report = v1.check_csv_with_policy(
    "金额,交易编号\n42.50,P01", strict_policy,
  )
  // 1. Batch inspection with failure isolation.
  let batch = v1.check_batch_with_policy(
    ["ok.csv", "broken.csv", "unreadable.csv"],
    path => {
      match path {
        "ok.csv" => Csv("金额,交易编号,Currency\n42.50,P01,CNY")
        "broken.csv" => Csv("\"transaction_id,amount")
        _ => ReadFailure("EACCES")
      }
    },
    strict_policy,
  )
  // 2. Contract diff (directional soundness + bidirectional binding preservation).
  let dir_diff = @drift.diff_contract_json(
    v1_json,
    v2_json,
    direction=ExistingExports,
  )
  let binding_diff = v1.diff(v2)
  // 3. Normalization with defaults and semicolon output, plus lossless reorder.
  let norm_opts : @drift.NormalizeOptions = {
    ..@drift.NormalizeOptions::default(),
    extra_columns: Drop,
    output_delimiter: Some(Semicolon),
    defaults: Map([("note", "N/A")]),
  }
  let (normalized, stats) = v1.normalize_csv(
    "金额,交易编号,Currency\n42.50,P01,CNY\n",
    options=norm_opts,
  )
  let reordered = v1.reorder_csv(
    "金额,交易编号,Currency\n42.50,P01,CNY\n",
  )
  let norm_header = normalized.split("\n").next().unwrap_or("")
  let reorder_header = reordered.split("\r\n").next().unwrap_or("")
  let impact = match dir_diff.summary.overall_impact {
    Compatible => "Compatible"
    ManualReview => "ManualReview"
    Breaking => "Breaking"
  }
  [
    "strict: compatible=\{strict_report.compatible}, matched=\{strict_report.mapping.length()}",
    "batch: ok=\{batch.summary.compatible}, parse=\{batch.summary.parse_errors}, read=\{batch.summary.read_errors}, complete=\{batch.summary.complete}",
    "diff: impact=\{impact}, backward=\{binding_diff.backward_compatible}, forward=\{binding_diff.forward_compatible}",
    "normalize: rows=\{stats.data_rows}, defaulted=\{stats.defaulted_columns}, header=\{norm_header}",
    "reorder: header=\{reorder_header}",
  ]
}

///|
fn main {
  let lines = try! run_workflow()
  println(lines.join("\n"))
}

///|
test "workflow example exercises strict check, batch, diff, normalize and reorder" {
  assert_eq(run_workflow(), [
    "strict: compatible=true, matched=2", "batch: ok=1, parse=1, read=1, complete=true",
    "diff: impact=ManualReview, backward=false, forward=false", "normalize: rows=1, defaulted=1, header=transaction_id;amount;note",
    "reorder: header=transaction_id,amount,Currency",
  ])
}
