///|
priv struct CheckCliOptions {
  contract_path : String
  csv_path : String
  as_json : Bool
  html_path : String?
  parse_opts : @drift.ContractParseOptions
  policy : @drift.CheckPolicy
}

///|
fn parse_check_args(rest : ArrayView[String]) -> CheckCliOptions raise CliError {
  let positional : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let mut as_json = false
  let mut html_path : String? = None
  let pb = PolicyBuilder::new()
  let mut after_double_dash = false
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    if !after_double_dash && arg == "--" {
      after_double_dash = true
      i += 1
      continue
    }
    if !after_double_dash {
      if pb.try_consume(rest, i, seen) is Some(next_i) {
        i = next_i
        continue
      }
      let (flag, inline_val) = split_option_token(arg)
      if flag == "--json" {
        require_no_inline_value(flag, inline_val)
        mark_unique_option(seen, flag)
        as_json = true
        i += 1
        continue
      }
      if flag == "--html" {
        mark_unique_option(seen, flag)
        let (val, next_i) = take_option_value(rest, i, flag, inline_val)
        html_path = Some(val)
        i = next_i
        continue
      }
      if arg.has_prefix("-") {
        raise CliError("unknown option: \{Json(arg).stringify()}")
      }
    }
    positional.push(arg)
    i += 1
  }
  guard positional.length() == 2 else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  require_non_empty_positional(positional[0], "contract path")
  require_non_empty_positional(positional[1], "CSV path")
  let (parse_opts, policy) = pb.build()
  {
    contract_path: positional[0],
    csv_path: positional[1],
    as_json,
    html_path,
    parse_opts,
    policy,
  }
}

///|
fn check_files_with_args(rest : ArrayView[String]) -> Int32 raise {
  let opts = parse_check_args(rest)
  let contract = read_contract_with_options(opts.contract_path, opts.parse_opts)
  let header = read_header(opts.csv_path, contract.separator())
  let report = contract.check_header_with_policy(header, opts.policy) catch {
    @drift.InvalidPolicy(msg) => raise CliError(msg)
  }
  if opts.html_path is Some(target) {
    write_report_safely(
      target,
      report.format_html(
        header=Some(header),
        contract=Some(contract.contract()),
      ),
    )
  }
  if opts.as_json {
    stdout(report.to_json().stringify(indent=2))
  } else {
    print_report(report)
  }
  if report.compatible {
    0
  } else {
    1
  }
}

///|
fn print_report(report : @drift.Report) -> Unit {
  let batch = StringBuilder()
  batch.write_string(
    if report.compatible {
      "Compatible header"
    } else {
      "Incompatible header"
    },
  )
  let mut lines = 1
  for issue in report.issues {
    let level = if issue.blocking { "ERROR" } else { "INFO" }
    let name = Json(issue.name).stringify()
    let columns = ToJson::to_json(issue.indices.map(fn(i) { i + 1 })).stringify()
    let detail = match issue.code {
      "empty_header" => "the header does not contain any columns"
      "blank_header" => "blank name at input columns \{columns}"
      "nul_header" => "NUL in the name at input column \{columns}"
      "duplicate_header" => "repeated name \{name} at input columns \{columns}"
      "extra_column" => "unexpected name \{name} at input column \{columns}"
      "missing_required" => "missing required column \{name}"
      "alias_used" => "input column \{columns} binds to \{name} by an alias"
      "ambiguous_column" => "input columns \{columns} all claim \{name}"
      "order_changed" =>
        "input columns \{columns} violate canonical relative order"
      "zero_matched_columns" => "header matched zero declared contract columns"
      "min_matched_columns" =>
        "matched column count \{name} is below the configured minimum"
      "min_match_ratio" =>
        "matched column ratio \{name} is below the configured minimum"
      "suspected_delimiter_mismatch" =>
        "input columns \{columns} appear delimited by \{name} instead of the contract delimiter"
      "invisible_char_header" =>
        "invisible or control character in unmatched header \{name} at input column \{columns}"
      "edge_whitespace_header" =>
        "leading or trailing whitespace in unmatched header \{name} at input column \{columns}"
      _ => "column \{name}, input positions \{columns}"
    }
    // Batch adjacent lines so wide reports do not queue one write per issue.
    if lines == 256 {
      stdout(terminal_text(batch.to_string()))
      batch.reset()
      lines = 0
    } else {
      batch.write_char('\n')
    }
    batch.write_string("\{level} [\{issue.code}] \{detail}")
    lines += 1
  }
  stdout(terminal_text(batch.to_string()))
}
