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
/// Split `--option=value` into `(option, Some(value))`. Plain tokens stay intact.
fn split_option_token(arg : String) -> (String, String?) {
  if arg.has_prefix("--") {
    match arg.split_once("=") {
      Some((flag, value)) => (flag.to_owned(), Some(value.to_owned()))
      None => (arg, None)
    }
  } else {
    (arg, None)
  }
}

///|
fn require_no_inline_value(
  flag : String,
  inline_val : String?,
) -> Unit raise CliError {
  if inline_val is Some(_) {
    raise CliError("option \{flag} does not accept a value")
  }
}

///|
fn mark_unique_option(
  seen : Map[String, Bool],
  flag : String,
) -> Unit raise CliError {
  if seen.contains(flag) {
    raise CliError("duplicate option: \{flag}")
  }
  seen[flag] = true
}

///|
/// Read a required non-empty option value.
/// - With `--opt=value`, hyphen-prefixed values (e.g. `--name=-*.csv`) are allowed.
/// - With `--opt <value>`, subsequent option-like tokens starting with `-` are rejected
///   so missing values never silently swallow later flags such as `--strict`.
fn take_option_value(
  args : ArrayView[String],
  i : Int32,
  flag : String,
  inline_val : String?,
) -> (String, Int32) raise CliError {
  match inline_val {
    Some(val) => {
      if val.is_empty() {
        raise CliError("empty value for \{flag}")
      }
      (val, i + 1)
    }
    None => {
      guard i + 1 < args.length() else {
        raise CliError("missing value for \{flag}")
      }
      let next = args[i + 1]
      if next.is_empty() {
        raise CliError("empty value for \{flag}")
      }
      if next == "--" || next.has_prefix("-") {
        raise CliError(
          "missing value for \{flag} (got option-like token \{Json(next).stringify()}; use \{flag}=\{next} if this value is intentional)",
        )
      }
      (next, i + 2)
    }
  }
}

///|
fn require_non_empty_positional(
  value : String,
  label : String,
) -> Unit raise CliError {
  if value.is_empty() {
    raise CliError("invalid \{label}: must not be empty")
  }
}

///|
fn is_blank_text(s : String) -> Bool {
  s.all(Char::is_whitespace)
}

///|
fn cli_lex_compare(a : String, b : String) -> Int32 {
  let sa = a.to_array()
  let sb = b.to_array()
  let limit = if sa.length() < sb.length() { sa.length() } else { sb.length() }
  for i = 0; i < limit; i = i + 1 {
    if sa[i] < sb[i] {
      return -1
    }
    if sa[i] > sb[i] {
      return 1
    }
  }
  if sa.length() < sb.length() {
    -1
  } else if sa.length() > sb.length() {
    1
  } else {
    0
  }
}

///|
priv struct SnapshotCliOptions {
  csv_path : String
  delimiter : @drift.Delimiter
}

///|
fn parse_snapshot_args(
  rest : ArrayView[String],
) -> SnapshotCliOptions raise CliError {
  let positional : Array[String] = []
  let mut after_double_dash = false
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    if !after_double_dash && arg == "--" {
      after_double_dash = true
      i += 1
      continue
    }
    if !after_double_dash && arg.has_prefix("-") {
      raise CliError("unknown option: \{Json(arg).stringify()}")
    }
    positional.push(arg)
    i += 1
  }
  guard positional.length() == 1 || positional.length() == 2 else {
    raise CliError("Invalid arguments.\n\{usage()}")
  }
  require_non_empty_positional(positional[0], "CSV path")
  let delimiter = if positional.length() == 2 {
    delimiter_named(positional[1])
  } else {
    @drift.Comma
  }
  { csv_path: positional[0], delimiter, }
}

///|
fn write_snapshot(opts : SnapshotCliOptions) -> Int32 raise {
  let header = read_header(opts.csv_path, opts.delimiter)
  let contract = @drift.snapshot_header(header, opts.delimiter) catch {
    @drift.InvalidContract(message) =>
      raise CliError(
        "CSV \{Json(opts.csv_path).stringify()}: \{diagnostic_detail(message)}",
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
/// Try to consume a shared policy CLI flag at index `i`. Enforces uniqueness,
/// mutual-exclusion (`--no-zero-matches` vs `--allow-zero-matches`), and strict
/// value reading (supporting `--opt=val` while preventing missing values from
/// swallowing subsequent flags).
fn PolicyBuilder::try_consume(
  self : PolicyBuilder,
  args : ArrayView[String],
  i : Int32,
  seen : Map[String, Bool],
) -> Int32? raise CliError {
  let (flag, inline_val) = split_option_token(args[i])
  match flag {
    "--strict" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      self.strict = true
      self.reject_unknown_fields = true
      Some(i + 1)
    }
    "--reject-unknown-fields" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      self.reject_unknown_fields = true
      Some(i + 1)
    }
    "--no-zero-matches" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      if seen.contains("--allow-zero-matches") {
        raise CliError(
          "conflicting options: --no-zero-matches and --allow-zero-matches cannot be used together",
        )
      }
      self.zero_override = Some(false)
      Some(i + 1)
    }
    "--allow-zero-matches" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      if seen.contains("--no-zero-matches") {
        raise CliError(
          "conflicting options: --no-zero-matches and --allow-zero-matches cannot be used together",
        )
      }
      self.zero_override = Some(true)
      Some(i + 1)
    }
    "--min-matched" => {
      mark_unique_option(seen, flag)
      let (raw, next_i) = take_option_value(args, i, flag, inline_val)
      self.min_matched = Some(parse_non_negative_int(raw, flag))
      Some(next_i)
    }
    "--min-match-ratio" => {
      mark_unique_option(seen, flag)
      let (raw, next_i) = take_option_value(args, i, flag, inline_val)
      self.min_ratio = Some(parse_ratio(raw, flag))
      Some(next_i)
    }
    _ => None
  }
}

///|
fn PolicyBuilder::build_with_base(
  self : PolicyBuilder,
  lenient_base : @drift.CheckPolicy,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  let parse_opts : @drift.ContractParseOptions = {
    reject_unknown_fields: self.reject_unknown_fields,
    reject_suspicious_names: self.strict,
  }
  let base = if self.strict {
    @drift.CheckPolicy::strict()
  } else {
    lenient_base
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
fn PolicyBuilder::build(
  self : PolicyBuilder,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  self.build_with_base(@drift.CheckPolicy::default())
}

///|
fn PolicyBuilder::build_for_normalize(
  self : PolicyBuilder,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  self.build_with_base(@drift.CheckPolicy::normalize_default())
}

///|
priv struct CheckCliOptions {
  contract_path : String
  csv_path : String
  as_json : Bool
  parse_opts : @drift.ContractParseOptions
  policy : @drift.CheckPolicy
}

///|
fn parse_check_args(rest : ArrayView[String]) -> CheckCliOptions raise CliError {
  let positional : Array[String] = []
  let seen : Map[String, Bool] = Map([])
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
      if flag == "--json" {
        require_no_inline_value(flag, inline_val)
        mark_unique_option(seen, flag)
        as_json = true
        i += 1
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
  fail_on_empty : Bool
  parse_opts : @drift.ContractParseOptions
  policy : @drift.CheckPolicy
}

///|
fn parse_batch_args(rest : ArrayView[String]) -> BatchCliOptions raise CliError {
  let positional : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let extensions : Array[String] = []
  let mut match_all_ext = false
  let mut has_explicit_filter = false
  let include_names : Array[String] = []
  let exclude_names : Array[String] = []
  let include_paths : Array[String] = []
  let exclude_paths : Array[String] = []
  let mut retry_from : String? = None
  let mut out_path : String? = None
  let mut as_json = false
  let mut show_progress = false
  let mut fail_on_empty = false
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
        "--progress" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          show_progress = true
          i += 1
          continue
        }
        "--fail-on-empty" => {
          require_no_inline_value(flag, inline_val)
          mark_unique_option(seen, flag)
          fail_on_empty = true
          i += 1
          continue
        }
        "--ext" => {
          let (ext, next_i) = take_option_value(rest, i, flag, inline_val)
          has_explicit_filter = true
          if ext == "*" {
            match_all_ext = true
          } else {
            extensions.push(ext)
          }
          i = next_i
          continue
        }
        "--name" => {
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          has_explicit_filter = true
          include_names.push(val)
          i = next_i
          continue
        }
        "--exclude-name" => {
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          has_explicit_filter = true
          exclude_names.push(val)
          i = next_i
          continue
        }
        "--path" => {
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          has_explicit_filter = true
          include_paths.push(val)
          i = next_i
          continue
        }
        "--exclude-path" => {
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          has_explicit_filter = true
          exclude_paths.push(val)
          i = next_i
          continue
        }
        "--retry-from" => {
          mark_unique_option(seen, flag)
          let (val, next_i) = take_option_value(rest, i, flag, inline_val)
          retry_from = Some(val)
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
  require_non_empty_positional(positional[1], "directory path")
  if retry_from is Some(_) && has_explicit_filter {
    raise CliError(
      "conflicting options: --retry-from cannot be combined with explicit filter options (--ext, --name, --exclude-name, --path, --exclude-path)",
    )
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
    fail_on_empty,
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
  let mut scan_errors : Array[@drift.ScanError] = []
  let mut batch_mode = "full"
  let mut saved_metadata_filter : @drift.BatchFilter? = None
  let (paths, filter) = match opts.retry_from {
    Some(report_path) => {
      batch_mode = "retry"
      let plan = read_retry_plan(
        report_path,
        contract,
        opts.policy,
        opts.policy.strict,
        fail_on_empty=Some(opts.fail_on_empty || opts.policy.strict),
      )
      let pass_all : @drift.BatchFilter = {
        extensions: [],
        include_names: [],
        exclude_names: [],
        include_paths: [],
        exclude_paths: [],
      }
      let effective_filter = match plan.filter {
        Some(f) => f
        None => @drift.BatchFilter::default()
      }
      saved_metadata_filter = plan.filter
      let combined : Array[String] = []
      let seen_paths : Map[String, Bool] = Map([])
      for p in plan.failed_files {
        if !seen_paths.contains(p) {
          seen_paths[p] = true
          combined.push(p)
        }
      }
      if !plan.failed_dirs.is_empty() {
        let rescan = scan_directory_subset(opts.dir_path, plan.failed_dirs)
        read_errors = rescan.read_errors
        scan_errors = rescan.scan_errors
        for p in rescan.files {
          if effective_filter.matches_path(p) && !seen_paths.contains(p) {
            seen_paths[p] = true
            combined.push(p)
          }
        }
        // Confirm target root directory exists without scanning unrelated subdirectories.
      } else if verify_directory_root(opts.dir_path) is Some(root_err) {
        scan_errors = [root_err]
      }
      combined.sort_by(cli_lex_compare)
      (combined, pass_all)
    }
    None => {
      let scanned = scan_directory(opts.dir_path)
      read_errors = scanned.read_errors
      scan_errors = scanned.scan_errors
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

  let batch_opts : @drift.BatchOptions = {
    fail_on_empty: opts.fail_on_empty || opts.policy.strict,
    mode: batch_mode,
  }
  let uninstall = node_install_cancel_hook(() => cancel.cancel())
  let raw_report = contract.check_batch_with_options(
    paths,
    fn(rel_path) {
      if read_errors.get(rel_path) is Some(scan_err) {
        return ReadFailure(scan_err)
      }
      let full = node_join_path(opts.dir_path, rel_path)
      read_header_classified(full, separator)
    },
    policy=opts.policy,
    filter~,
    scan_errors~,
    options=batch_opts,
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

  let report = match saved_metadata_filter {
    Some(orig_filter) =>
      {
        ..raw_report,
        metadata: { ..raw_report.metadata, filter: orig_filter, },
      }
    None => raw_report
  }

  // Only execution cancellation aborts without writing a report (exit 2).
  // Completed runs with directory scan errors or empty-task failure emit an
  // explicitly non-passing report (complete=false / empty_failed=true) and exit 1.
  if report.summary.cancelled || !report.summary.finished {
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
  both : Bool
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
  let seen : Map[String, Bool] = Map([])
  let mut both = false
  let mut direction : @drift.CompatibilityDirection = ExistingExports
  let mut fail_on_review = false
  let mut out_path : String? = None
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
  {
    both,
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
                  "invalid --default value \{Json(spec).stringify()}: column name must not be empty",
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
              raise CliError(
                "invalid --default value \{Json(spec).stringify()}: expected column=value",
              )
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
      "Normalized \{stats.data_rows} data row(s) (\{stats.input_columns} -> \{stats.output_columns} columns, delimiter=\{stats.output_delimiter}) to \{opts.out_path}",
    )
    for warning in stats.warnings {
      buf.write_string("\nWARNING: \{warning}")
    }
    stdout(terminal_text(buf.to_string()))
  }
  0
}

///|
fn usage() -> String {
  (
    #|Usage:
    #|  exportdrift snapshot [--] <csv> [comma|semicolon|tab]
    #|  exportdrift check <contract.json> <csv> [--strict] [--reject-unknown-fields] [--no-zero-matches|--allow-zero-matches] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|  exportdrift scan <contract.json> <dir> [--failures-only] [--json]
    #|  exportdrift diff <old-contract.json> <new-contract.json> --both [--json] [--out <file>]
    #|  exportdrift normalize <contract.json> <csv> <new-output.csv>
    #|  exportdrift batch <contract.json> <dir> [--ext <ext>] [--name <glob>] [--exclude-name <glob>] [--path <glob>] [--exclude-path <glob>] [--retry-from <report.json>] [--fail-on-empty] [--out <file>] [--progress] [--strict] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|  exportdrift diff <old-contract.json> <new-contract.json> [--direction existing|downstream] [--fail-on-review] [--out <file>] [--json]
    #|  exportdrift normalize <contract.json> <csv> --out <output.csv> [--extra keep|drop|reject] [--delimiter comma|semicolon|tab] [--default <col=val>] [--line-ending lf|crlf] [--bom] [--strict] [--allow-zero-matches|--no-zero-matches] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|Notes: Pass `--option=<value>` for hyphen-prefixed option values, and `--` before hyphen-prefixed positional file names.
    #|For scan and positional normalize, prefix hyphen-leading paths with ./.
    #|Output files (--out and positional normalize) refuse to overwrite and require a filesystem supporting hard links.
    #|Positional normalize preserves extras and omits absent columns (CRLF). --out fills absent optional columns (LF default, supports --strict/--json).
    #|diff --both checks binding preservation and exits 1 only for backward incompatibility (forward-only exits 0).
    #|Exit codes: 0 compatible (or empty scan); 1 drift, failed/incomplete batch, or breaking/reviewed contract change; 2 invalid input/usage, I/O or scan read/parse error, or cancelled.
  )
}

///|
fn run(args : Array[String]) -> Int32 raise {
  if args[:] is ["scan", contract, dir, ..] &&
    (
      contract.has_prefix("-") ||
      dir.has_prefix("-") ||
      contract.is_empty() ||
      dir.is_empty()
    ) {
    raise CliError(
      "Invalid arguments for scan: expected non-empty contract and directory paths (prefix hyphen-leading paths with ./).\n" +
      usage(),
    )
  }
  match args[:] {
    ["snapshot", .. rest] => write_snapshot(parse_snapshot_args(rest))
    ["check", .. rest] => check_files_with_args(rest)
    ["scan", contract, directory] =>
      scan_csv_directory(contract, directory, false)
    ["scan", contract, directory, "--json"] =>
      scan_csv_directory(contract, directory, true)
    ["scan", contract, directory, "--failures-only"] =>
      scan_csv_directory(contract, directory, false, failures_only=true)
    ["scan", contract, directory, "--failures-only", "--json"]
    | ["scan", contract, directory, "--json", "--failures-only"] =>
      scan_csv_directory(contract, directory, true, failures_only=true)
    ["normalize", contract, input, output] if !contract.has_prefix("-") &&
      !input.has_prefix("-") &&
      !output.has_prefix("-") => {
      require_non_empty_positional(contract, "contract path")
      require_non_empty_positional(input, "input path")
      require_non_empty_positional(output, "output path")
      reorder_file(contract, input, output)
    }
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
