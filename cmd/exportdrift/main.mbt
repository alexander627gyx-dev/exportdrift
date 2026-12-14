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
fn usage() -> String {
  (
    #|Usage:
    #|  exportdrift snapshot <csv> [comma|semicolon|tab]
    #|  exportdrift check <contract.json> <csv> [--json]
    #|Check exit codes: 0 compatible; 1 drift; 2 invalid input, usage, or I/O error.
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
