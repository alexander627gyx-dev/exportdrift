///|
extern "js" fn watch_output_errors() -> Unit =
  #| () => {
  #|   process.stderr.on("error", () => { process.exitCode = 2; });
  #|   process.stdout.on("error", error => {
  #|     process.exitCode = 2;
  #|     process.stderr.write("Cannot write to stdout: " + (error.code || "I/O error") + "\n");
  #|   });
  #| }

///|
extern "js" fn stdout(text : String) -> Unit =
  #| (text) => { process.stdout.write(text + "\n"); }

///|
fn delimiter_named(name : String) -> @drift.Delimiter raise CliError {
  match name {
    "comma" => @drift.Comma
    "semicolon" => @drift.Semicolon
    "tab" => @drift.Tab
    _ => raise CliError("expected comma, semicolon, or tab as delimiter")
  }
}

///|
fn write_snapshot(path : String, delimiter : @drift.Delimiter) -> Int32 raise {
  let header = read_header(path, delimiter)
  let contract = @drift.snapshot_header(header, delimiter) catch {
    @drift.InvalidContract(message) =>
      raise CliError(
        "CSV \{Json(path).stringify()}: \{diagnostic_detail(message)}",
      )
  }
  stdout(contract.to_json().stringify(indent=2))
  0
}

///|
priv struct PolicyBuilder {
  mut strict : Bool
  mut reject_unknown_fields : Bool
  mut zero_override : Bool?
  mut min_matched : Int32?
  mut min_ratio : Double?
}

///|
fn PolicyBuilder::new() -> PolicyBuilder {
  {
    strict: false,
    reject_unknown_fields: false,
    zero_override: None,
    min_matched: None,
    min_ratio: None,
  }
}

///|
fn parse_non_negative_int(raw : String, flag : String) -> Int32 raise CliError {
  if raw.is_empty() {
    raise CliError("invalid \{flag} value: expected non-negative integer")
  }
  let mut value : Int32 = 0
  for ch in raw {
    if ch < '0' || ch > '9' {
      raise CliError(
        "invalid \{flag} value \{Json(raw).stringify()}: expected non-negative integer",
      )
    }
    let digit = ch.to_int() - '0'.to_int()
    if value > 214748364 || (value == 214748364 && digit > 7) {
      raise CliError("invalid \{flag} value: integer overflow")
    }
    value = value * 10 + digit
  }
  value
}

///|
fn parse_ratio(raw : String, flag : String) -> Double raise CliError {
  let parsed = @json.parse(raw) catch {
    _ =>
      raise CliError(
        "invalid \{flag} value \{Json(raw).stringify()}: expected number between 0 and 1",
      )
  }
  match parsed {
    Number(v, ..) if !v.is_nan() && v >= 0.0 && v <= 1.0 => v
    _ =>
      raise CliError(
        "invalid \{flag} value \{Json(raw).stringify()}: expected number between 0 and 1",
      )
  }
}

///|
/// Try to consume a shared policy CLI flag at index `i`. Returns `Some(next_i)`
/// if consumed, or `None` if the argument is not a policy flag.
fn PolicyBuilder::try_consume(
  self : PolicyBuilder,
  args : ArrayView[String],
  i : Int32,
) -> Int32? raise CliError {
  match args[i] {
    "--strict" => {
      self.strict = true
      self.reject_unknown_fields = true
      Some(i + 1)
    }
    "--reject-unknown-fields" => {
      self.reject_unknown_fields = true
      Some(i + 1)
    }
    "--no-zero-matches" => {
      self.zero_override = Some(false)
      Some(i + 1)
    }
    "--allow-zero-matches" => {
      self.zero_override = Some(true)
      Some(i + 1)
    }
    "--min-matched" => {
      guard i + 1 < args.length() else {
        raise CliError("missing value for --min-matched")
      }
      self.min_matched = Some(
        parse_non_negative_int(args[i + 1], "--min-matched"),
      )
      Some(i + 2)
    }
    "--min-match-ratio" => {
      guard i + 1 < args.length() else {
        raise CliError("missing value for --min-match-ratio")
      }
      self.min_ratio = Some(parse_ratio(args[i + 1], "--min-match-ratio"))
      Some(i + 2)
    }
    _ => None
  }
}

///|
fn PolicyBuilder::build(
  self : PolicyBuilder,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  let parse_opts : @drift.ContractParseOptions = {
    reject_unknown_fields: self.reject_unknown_fields,
    reject_suspicious_names: self.strict,
  }
  let base = if self.strict {
    @drift.CheckPolicy::strict()
  } else {
    @drift.CheckPolicy::default()
  }
  let allow_zero = match self.zero_override {
    Some(v) => v
    None => base.allow_zero_matches
  }
  let policy : @drift.CheckPolicy = {
    ..base,
    allow_zero_matches: allow_zero,
    min_matched_columns: self.min_matched,
    min_match_ratio: self.min_ratio,
  }
  policy.validate() catch {
    @drift.InvalidPolicy(msg) => raise CliError(msg)
  }
  (parse_opts, policy)
}

///|
fn check_files_with_args(rest : ArrayView[String]) -> Int32 raise {
  let positional : Array[String] = []
  let mut as_json = false
  let pb = PolicyBuilder::new()
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    if arg == "--json" {
      as_json = true
      i += 1
    } else if pb.try_consume(rest, i) is Some(next_i) {
      i = next_i
    } else if arg.has_prefix("-") {
      raise CliError("Invalid arguments.\n\{usage()}")
    } else {
      positional.push(arg)
      i += 1
    }
  }
  guard positional.length() == 2 else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  let (parse_opts, policy) = pb.build()
  let contract = read_contract_with_options(positional[0], parse_opts)
  let header = read_header(positional[1], contract.separator())
  let report = contract.check_header_with_policy(header, policy) catch {
    @drift.InvalidPolicy(msg) => raise CliError(msg)
  }
  if as_json {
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

///|
priv struct BatchCliOptions {
  contract_path : String
  dir_path : String
  extensions : Array[String]
  include_names : Array[String]
  exclude_names : Array[String]
  include_paths : Array[String]
  exclude_paths : Array[String]
  retry_from : String?
  out_path : String?
  as_json : Bool
  show_progress : Bool
  parse_opts : @drift.ContractParseOptions
  policy : @drift.CheckPolicy
}

///|
fn parse_batch_args(rest : ArrayView[String]) -> BatchCliOptions raise CliError {
  let positional : Array[String] = []
  let extensions : Array[String] = []
  let mut match_all_ext = false
  let include_names : Array[String] = []
  let exclude_names : Array[String] = []
  let include_paths : Array[String] = []
  let exclude_paths : Array[String] = []
  let mut retry_from : String? = None
  let mut out_path : String? = None
  let mut as_json = false
  let mut show_progress = false
  let pb = PolicyBuilder::new()
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    if pb.try_consume(rest, i) is Some(next_i) {
      i = next_i
      continue
    }
    match arg {
      "--json" => {
        as_json = true
        i += 1
      }
      "--progress" => {
        show_progress = true
        i += 1
      }
      "--ext" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --ext")
        }
        let ext = rest[i + 1]
        if ext == "*" {
          match_all_ext = true
        } else {
          extensions.push(ext)
        }
        i += 2
      }
      "--name" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --name")
        }
        include_names.push(rest[i + 1])
        i += 2
      }
      "--exclude-name" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --exclude-name")
        }
        exclude_names.push(rest[i + 1])
        i += 2
      }
      "--path" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --path")
        }
        include_paths.push(rest[i + 1])
        i += 2
      }
      "--exclude-path" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --exclude-path")
        }
        exclude_paths.push(rest[i + 1])
        i += 2
      }
      "--retry-from" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --retry-from")
        }
        retry_from = Some(rest[i + 1])
        i += 2
      }
      "--out" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --out")
        }
        out_path = Some(rest[i + 1])
        i += 2
      }
      _ if arg.has_prefix("-") =>
        raise CliError("unknown option: \{Json(arg).stringify()}")
      _ => {
        positional.push(arg)
        i += 1
      }
    }
  }
  guard positional.length() == 2 else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  let final_ext = if match_all_ext {
    []
  } else if extensions.is_empty() {
    [".csv"]
  } else {
    extensions
  }
  let (parse_opts, policy) = pb.build()
  {
    contract_path: positional[0],
    dir_path: positional[1],
    extensions: final_ext,
    include_names,
    exclude_names,
    include_paths,
    exclude_paths,
    retry_from,
    out_path,
    as_json,
    show_progress,
    parse_opts,
    policy,
  }
}

///|
fn run_batch_with_cancel(
  opts : BatchCliOptions,
  cancel : @drift.CancellationToken,
) -> Int32 raise {
  let contract = read_contract_with_options(opts.contract_path, opts.parse_opts)
  let separator = contract.separator()
  let mut read_errors : Map[String, String] = Map([])
  let (paths, filter) = match opts.retry_from {
    Some(report_path) => {
      // Ensure the root directory still exists before retrying failed entries.
      ignore(scan_directory(opts.dir_path))
      let failed_paths = read_retry_paths(report_path)
      let pass_all : @drift.BatchFilter = {
        extensions: [],
        include_names: [],
        exclude_names: [],
        include_paths: [],
        exclude_paths: [],
      }
      (failed_paths, pass_all)
    }
    None => {
      let scanned = scan_directory(opts.dir_path)
      read_errors = scanned.read_errors
      let filter : @drift.BatchFilter = {
        extensions: opts.extensions,
        include_names: opts.include_names,
        exclude_names: opts.exclude_names,
        include_paths: opts.include_paths,
        exclude_paths: opts.exclude_paths,
      }
      (scanned.files, filter)
    }
  }

  let uninstall = node_install_cancel_hook(() => cancel.cancel())
  let report = contract.check_batch_with_policy(
    paths,
    fn(rel_path) {
      if read_errors.get(rel_path) is Some(scan_err) {
        return ReadFailure(scan_err)
      }
      let full = node_join_path(opts.dir_path, rel_path)
      read_header_classified(full, separator)
    },
    opts.policy,
    filter~,
    on_progress=fn(ev) {
      if opts.show_progress {
        stderr("[\{ev.processed}/\{ev.total}] \{ev.status.label()} \{ev.path}")
      }
    },
    cancel~,
  ) catch {
    @drift.InvalidPolicy(msg) => {
      uninstall()
      raise CliError(msg)
    }
  }
  uninstall()

  if report.summary.cancelled || !report.summary.complete {
    stderr(
      "Batch inspection cancelled after \{report.summary.processed}/\{report.summary.total_selected} file(s); no output file was published.",
    )
    return 2
  }

  let rendered = if opts.as_json {
    report.to_json().stringify(indent=2)
  } else {
    terminal_text(report.format_text())
  }
  match opts.out_path {
    Some(target) => write_report_safely(target, rendered)
    None => stdout(rendered)
  }
  if report.all_compatible() {
    0
  } else {
    1
  }
}

///|
priv struct DiffCliOptions {
  old_path : String
  new_path : String
  direction : @drift.CompatibilityDirection
  fail_on_review : Bool
  out_path : String?
  as_json : Bool
}

///|
fn parse_diff_args(rest : ArrayView[String]) -> DiffCliOptions raise CliError {
  let positional : Array[String] = []
  let mut direction : @drift.CompatibilityDirection = ExistingExports
  let mut fail_on_review = false
  let mut out_path : String? = None
  let mut as_json = false
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    match arg {
      "--json" => {
        as_json = true
        i += 1
      }
      "--fail-on-review" => {
        fail_on_review = true
        i += 1
      }
      "--direction" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --direction")
        }
        direction = match rest[i + 1] {
          "existing" | "existing_exports" => ExistingExports
          "downstream" | "downstream_consumer" => DownstreamConsumer
          other =>
            raise CliError(
              "unsupported --direction value \{Json(other).stringify()}: expected existing or downstream",
            )
        }
        i += 2
      }
      "--out" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --out")
        }
        out_path = Some(rest[i + 1])
        i += 2
      }
      _ if arg.has_prefix("-") =>
        raise CliError("unknown option: \{Json(arg).stringify()}")
      _ => {
        positional.push(arg)
        i += 1
      }
    }
  }
  guard positional.length() == 2 else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  {
    old_path: positional[0],
    new_path: positional[1],
    direction,
    fail_on_review,
    out_path,
    as_json,
  }
}

///|
fn diff_files(opts : DiffCliOptions) -> Int32 raise {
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
  if diff.is_breaking() || (opts.fail_on_review && diff.needs_review()) {
    1
  } else {
    0
  }
}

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
  let mut out_path = ""
  let mut extra_columns : @drift.ExtraColumnsPolicy = Drop
  let mut output_delimiter : @drift.Delimiter? = None
  let defaults : Map[String, String] = Map([])
  let mut line_ending : @drift.LineEnding = Lf
  let mut write_bom = false
  let mut as_json = false
  let pb = PolicyBuilder::new()
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    if pb.try_consume(rest, i) is Some(next_i) {
      i = next_i
      continue
    }
    match arg {
      "--json" => {
        as_json = true
        i += 1
      }
      "--bom" => {
        write_bom = true
        i += 1
      }
      "--out" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --out")
        }
        out_path = rest[i + 1]
        i += 2
      }
      "--extra" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --extra")
        }
        extra_columns = match rest[i + 1] {
          "keep" => Keep
          "drop" => Drop
          "reject" => Reject
          other =>
            raise CliError(
              "unsupported --extra value \{Json(other).stringify()}: expected keep, drop, or reject",
            )
        }
        i += 2
      }
      "--delimiter" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --delimiter")
        }
        output_delimiter = Some(delimiter_named(rest[i + 1]))
        i += 2
      }
      "--line-ending" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --line-ending")
        }
        line_ending = match rest[i + 1] {
          "lf" => Lf
          "crlf" => Crlf
          other =>
            raise CliError(
              "unsupported --line-ending value \{Json(other).stringify()}: expected lf or crlf",
            )
        }
        i += 2
      }
      "--default" => {
        guard i + 1 < rest.length() else {
          raise CliError("missing value for --default")
        }
        let spec = rest[i + 1]
        match spec.split_once("=") {
          Some((col, val)) => defaults[col.to_owned()] = val.to_owned()
          None =>
            raise CliError(
              "invalid --default value \{Json(spec).stringify()}: expected column=value",
            )
        }
        i += 2
      }
      _ if arg.has_prefix("-") =>
        raise CliError("unknown option: \{Json(arg).stringify()}")
      _ => {
        positional.push(arg)
        i += 1
      }
    }
  }
  guard positional.length() == 2 && !out_path.is_empty() else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  let (parse_opts, policy) = pb.build()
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
      stdout(terminal_text(stream_err[6:].to_owned()))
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
    stdout(
      terminal_text(
        "Normalized \{stats.data_rows} data row(s) (\{stats.input_columns} -> \{stats.output_columns} columns, delimiter=\{stats.output_delimiter}) to \{opts.out_path}",
      ),
    )
  }
  0
}

///|
fn usage() -> String {
  (
    #|Usage:
    #|  exportdrift snapshot <csv> [comma|semicolon|tab]
    #|  exportdrift check <contract.json> <csv> [--strict] [--reject-unknown-fields] [--no-zero-matches|--allow-zero-matches] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|  exportdrift batch <contract.json> <dir> [--ext <ext>] [--name <glob>] [--exclude-name <glob>] [--path <glob>] [--exclude-path <glob>] [--retry-from <report.json>] [--out <file>] [--progress] [--strict] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|  exportdrift diff <old-contract.json> <new-contract.json> [--direction existing|downstream] [--fail-on-review] [--out <file>] [--json]
    #|  exportdrift normalize <contract.json> <csv> --out <output.csv> [--extra keep|drop|reject] [--delimiter comma|semicolon|tab] [--default <col=val>] [--line-ending lf|crlf] [--bom] [--strict] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|Exit codes: 0 compatible; 1 drift, failed files, or breaking contract change; 2 invalid input, usage, I/O error, or cancelled.
  )
}

///|
fn run(args : Array[String]) -> Int32 raise {
  match args[:] {
    ["snapshot", csv] => write_snapshot(csv, @drift.Comma)
    ["snapshot", csv, delimiter] =>
      write_snapshot(csv, delimiter_named(delimiter))
    ["check", .. rest] => check_files_with_args(rest)
    ["batch", .. rest] => {
      let opts = parse_batch_args(rest)
      run_batch_with_cancel(opts, @drift.CancellationToken::new())
    }
    ["diff", .. rest] => diff_files(parse_diff_args(rest))
    ["normalize", .. rest] => {
      let opts = parse_normalize_args(rest)
      run_normalize_with_cancel(opts, @drift.CancellationToken::new())
    }
    ["--help"] | ["-h"] => {
      stdout(usage())
      0
    }
    _ => {
      stderr("Invalid arguments.\n\{usage()}")
      2
    }
  }
}

///|
fn execute(argv : String) -> Int32 {
  try {
    let args : Array[String] = @json.from_json(@json.parse(argv))
    run(args)
  } catch {
    CliError(message) | @drift.InvalidContract(message) => {
      stderr(message)
      2
    }
    error => {
      stderr(error.to_string())
      2
    }
  }
}

///|
fn main {
  watch_output_errors()
  exit_with(execute(node_args()))
}
