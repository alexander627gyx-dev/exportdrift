///|
priv struct NormalizeCliOptions {
  contract_path : String
  input_path : String
  out_path : String
  extra_columns : @drift.ExtraColumnsPolicy
  output_delimiter : @drift.Delimiter?
  defaults : Map[String, String]
  line_ending : @drift.LineEnding
  write_bom : Bool
  as_json : Bool
  parse_opts : @drift.ContractParseOptions
  policy : @drift.CheckPolicy
}

///|
fn parse_normalize_args(
  rest : ArrayView[String],
) -> NormalizeCliOptions raise CliError {
  let positional : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let mut out_path = ""
  let mut extra_columns : @drift.ExtraColumnsPolicy = Drop
  let mut output_delimiter : @drift.Delimiter? = None
  let defaults : Map[String, String] = Map([])
  let mut line_ending : @drift.LineEnding = Lf
  let mut write_bom = false
  let mut as_json = false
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
      match flag {
        "--json" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          as_json = true
          i += 1
          continue
        }
        "--bom" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          write_bom = true
          i += 1
          continue
        }
        "--out" => {
          mark_unique_option(seen, flag)
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          out_path = val
          i = next_i
          continue
        }
        "--extra" => {
          mark_unique_option(seen, flag)
          let (raw, next_i) = take_option_value(rest, i, flag, inline_val)
          extra_columns = match raw {
            "keep" => Keep
            "drop" => Drop
            "reject" => Reject
            other =>
              raise CliError(
                "unsupported --extra value \{Json(other).stringify()}: expected keep, drop, or reject",
              )
          }
          i = next_i
          continue
        }
        "--delimiter" => {
          mark_unique_option(seen, flag)
          let (raw, next_i) = take_option_value(rest, i, flag, inline_val)
          output_delimiter = Some(delimiter_named(raw))
          i = next_i
          continue
        }
        "--line-ending" => {
          mark_unique_option(seen, flag)
          let (raw, next_i) = take_option_value(rest, i, flag, inline_val)
          line_ending = match raw {
            "lf" => Lf
            "crlf" => Crlf
            other =>
              raise CliError(
                "unsupported --line-ending value \{Json(other).stringify()}: expected lf or crlf",
              )
          }
          i = next_i
          continue
        }
        "--default" => {
          let (spec, next_i) = take_option_value(rest, i, flag, inline_val)
          match spec.split_once("=") {
            Some((col, val)) => {
              let col_name = col.to_owned()
              if col_name.is_empty() || is_blank_text(col_name) {
                raise CliError(
                  "invalid --default value: column name must not be empty",
                )
              }
              if defaults.contains(col_name) {
                raise CliError(
                  "duplicate --default for column \{Json(col_name).stringify()}",
                )
              }
              defaults[col_name] = val.to_owned()
            }
            None =>
              raise CliError("invalid --default value: expected column=value")
          }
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
  require_non_empty_positional(positional[0], "contract path")
  require_non_empty_positional(positional[1], "CSV path")
  guard !out_path.is_empty() else {
    raise CliError("missing required option: --out")
  }
  let (parse_opts, policy) = pb.build_for_normalize()
  {
    contract_path: positional[0],
    input_path: positional[1],
    out_path,
    extra_columns,
    output_delimiter,
    defaults,
    line_ending,
    write_bom,
    as_json,
    parse_opts,
    policy,
  }
}

///|
fn run_normalize_with_cancel(
  opts : NormalizeCliOptions,
  cancel : @drift.CancellationToken,
) -> Int32 raise {
  let prepared = read_contract_with_options(opts.contract_path, opts.parse_opts)
  let norm_opts : @drift.NormalizeOptions = {
    extra_columns: opts.extra_columns,
    output_delimiter: opts.output_delimiter,
    defaults: opts.defaults,
    line_ending: opts.line_ending,
    write_bom: opts.write_bom,
  }
  let normalizer = @drift.CsvNormalizer::new(
    prepared,
    options=norm_opts,
    policy=opts.policy,
  ) catch {
    error => raise CliError(error.description())
  }
  let uninstall = node_install_cancel_hook(() => cancel.cancel())
  let mut write_error : String = ""
  let mut header_checked = false
  let output_delimiter = opts.output_delimiter.unwrap_or(prepared.separator())
  let stream_err = node_stream_normalize(
    opts.input_path,
    opts.out_path,
    () => cancel.is_cancelled(),
    (chunk, eof, write_chunk) => {
      try {
        normalizer.feed(
          chunk,
          eof~,
          out => {
            // CsvNormalizer emits complete records, including any output BOM.
            if !header_checked {
              check_header_size(out, output_delimiter) catch {
                CliError(reason) => write_error = reason
              }
              header_checked = true
            }
            if write_error.is_empty() {
              let err = write_chunk(out)
              if !err.is_empty() {
                write_error = err
              }
            }
          },
          cancel~,
        )
        if !write_error.is_empty() {
          "IO:Output \{Json(opts.out_path).stringify()}: \{write_error}"
        } else {
          ""
        }
      } catch {
        @drift.IncompatibleHeader(_) as err =>
          "DRIFT:CSV \{Json(opts.input_path).stringify()}: \{err.description()}"
        @drift.RejectedExtraColumns(_) as err =>
          "DRIFT:CSV \{Json(opts.input_path).stringify()}: \{err.description()}"
        @drift.Cancelled(_) as err => "CANCELLED:\{err.description()}"
        err =>
          "PARSE:CSV \{Json(opts.input_path).stringify()}: \{err.description()}"
      }
    },
  )
  uninstall()
  if !stream_err.is_empty() {
    if stream_err.has_prefix("DRIFT:") {
      let msg = stream_err[6:].to_owned()
      if opts.as_json {
        let payload : Json = {
          "normalized": Json::boolean(false),
          "error": Json::string(msg),
        }
        stdout(payload.stringify(indent=2))
      } else {
        stdout(terminal_text(msg))
      }
      return 1
    }
    let detail = if stream_err.has_prefix("IO:") {
      stream_err[3:].to_owned()
    } else if stream_err.has_prefix("PARSE:") {
      stream_err[6:].to_owned()
    } else if stream_err.has_prefix("CANCELLED:") {
      stream_err[10:].to_owned()
    } else {
      stream_err
    }
    stderr(detail)
    return 2
  }
  let stats = normalizer.stats()
  if opts.as_json {
    stdout(stats.to_json().stringify(indent=2))
  } else {
    let buf = StringBuilder()
    buf.write_string(
      "Normalized \{stats.data_rows} data row(s) (\{stats.input_columns} -> \{stats.output_columns} columns, delimiter=\{stats.output_delimiter}) to \{path_for_text(opts.out_path)}",
    )
    for warning in stats.warnings {
      buf.write_string("\nWARNING: \{warning}")
    }
    stdout(terminal_text(buf.to_string()))
  }
  0
}
