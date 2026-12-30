///|
priv struct DiffCliOptions {
  both : Bool
  old_path : String
  new_path : String
  direction : @drift.CompatibilityDirection
  fail_on_review : Bool
  out_path : String?
  html_path : String?
  as_json : Bool
}

///|
fn parse_diff_args(rest : ArrayView[String]) -> DiffCliOptions raise CliError {
  let positional : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let mut both = false
  let mut direction : @drift.CompatibilityDirection = ExistingExports
  let mut fail_on_review = false
  let mut out_path : String? = None
  let mut html_path : String? = None
  let mut as_json = false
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
      let (flag, inline_val) = split_option_token(arg)
      match flag {
        "--json" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          as_json = true
          i += 1
          continue
        }
        "--both" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          both = true
          i += 1
          continue
        }
        "--fail-on-review" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          fail_on_review = true
          i += 1
          continue
        }
        "--direction" => {
          mark_unique_option(seen, flag)
          let (raw, next_i) = take_option_value(rest, i, flag, inline_val)
          direction = match raw {
            "existing" | "existing_exports" => ExistingExports
            "downstream" | "downstream_consumer" => DownstreamConsumer
            other =>
              raise CliError(
                "unsupported --direction value \{Json(other).stringify()}: expected existing or downstream",
              )
          }
          i = next_i
          continue
        }
        "--out" => {
          mark_unique_option(seen, flag)
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          out_path = Some(val)
          i = next_i
          continue
        }
        "--html" => {
          mark_unique_option(seen, flag)
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          html_path = Some(val)
          i = next_i
          continue
        }
        _ if arg.has_prefix("-") =>
          raise CliError("unknown option: \{Json(arg).stringify()}")
        _ => ()
      }
    }
    positional.push(arg)
    i += 1
  }
  guard positional.length() == 2 else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  require_non_empty_positional(positional[0], "old contract path")
  require_non_empty_positional(positional[1], "new contract path")
  if both && (seen.contains("--direction") || fail_on_review) {
    raise CliError(
      "--both cannot be combined with --direction or --fail-on-review",
    )
  }
  if out_path is Some(o) && html_path is Some(h) && o == h {
    raise CliError(
      "conflicting options: --out and --html must point to different files",
    )
  }
  {
    both,
    old_path: positional[0],
    new_path: positional[1],
    direction,
    fail_on_review,
    out_path,
    html_path,
    as_json,
  }
}

///|
fn diff_files(opts : DiffCliOptions) -> Int32 raise {
  if opts.both {
    return compare_bindings(opts)
  }
  let old_contract = read_contract(opts.old_path).contract()
  let new_contract = read_contract(opts.new_path).contract()
  let diff = @drift.diff_contracts(
    old_contract,
    new_contract,
    direction=opts.direction,
  )
  let rendered = if opts.as_json {
    diff.to_json().stringify(indent=2)
  } else {
    terminal_text(diff.format_text())
  }
  match opts.out_path {
    Some(target) => write_report_safely(target, rendered)
    None => stdout(rendered)
  }
  if opts.html_path is Some(target) {
    write_report_safely(target, diff.format_html())
  }
  if diff.is_breaking() || (opts.fail_on_review && diff.needs_review()) {
    1
  } else {
    0
  }
}
