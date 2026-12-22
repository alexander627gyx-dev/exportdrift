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
