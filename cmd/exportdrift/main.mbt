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
fn check_files(
  contract_path : String,
  path : String,
  as_json : Bool,
) -> Int32 raise {
  let contract = read_contract(contract_path)
  let header = read_header(path, contract.separator())
  let report = contract.check_header(header)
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
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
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
  }
}

///|
fn run_batch_with_cancel(
  opts : BatchCliOptions,
  cancel : @drift.CancellationToken,
) -> Int32 raise {
  let contract = read_contract(opts.contract_path)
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
  let report = contract.check_batch(
    paths,
    fn(rel_path) {
      if read_errors.get(rel_path) is Some(scan_err) {
        return ReadFailure(scan_err)
      }
      let full = node_join_path(opts.dir_path, rel_path)
      read_header_classified(full, separator)
    },
    filter~,
    on_progress=fn(ev) {
      if opts.show_progress {
        stderr("[\{ev.processed}/\{ev.total}] \{ev.status.label()} \{ev.path}")
      }
    },
    cancel~,
  )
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
fn usage() -> String {
  (
    #|Usage:
    #|  exportdrift snapshot <csv> [comma|semicolon|tab]
    #|  exportdrift check <contract.json> <csv> [--json]
    #|  exportdrift batch <contract.json> <dir> [--ext <ext>] [--name <glob>] [--exclude-name <glob>] [--path <glob>] [--exclude-path <glob>] [--retry-from <report.json>] [--out <file>] [--progress] [--json]
    #|  exportdrift diff <old-contract.json> <new-contract.json> [--direction existing|downstream] [--fail-on-review] [--out <file>] [--json]
    #|Exit codes: 0 compatible; 1 drift, failed files, or breaking contract change; 2 invalid input, usage, I/O error, or cancelled.
  )
}

///|
fn run(args : Array[String]) -> Int32 raise {
  match args[:] {
    ["snapshot", csv] => write_snapshot(csv, @drift.Comma)
    ["snapshot", csv, delimiter] =>
      write_snapshot(csv, delimiter_named(delimiter))
    ["check", contract, csv] => check_files(contract, csv, false)
    ["check", contract, csv, "--json"] => check_files(contract, csv, true)
    ["batch", .. rest] => {
      let opts = parse_batch_args(rest)
      run_batch_with_cancel(opts, @drift.CancellationToken::new())
    }
    ["diff", .. rest] => diff_files(parse_diff_args(rest))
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
