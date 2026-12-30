///|
fn usage() -> String {
  (
    #|Usage:
    #|  exportdrift snapshot [--] <csv> [comma|semicolon|tab]
    #|  exportdrift check <contract.json> <csv> [--strict] [--reject-unknown-fields] [--no-zero-matches|--allow-zero-matches] [--min-matched <n>] [--min-match-ratio <0..1>] [--html <file>] [--json]
    #|  exportdrift scan <contract.json> <dir> [--failures-only] [--json]
    #|  exportdrift diff <old-contract.json> <new-contract.json> --both [--out <file>] [--html <file>] [--json]
    #|  exportdrift normalize <contract.json> <csv> <new-output.csv>
    #|  exportdrift batch <contract.json> <dir> [--ext <ext>] [--name <glob>] [--exclude-name <glob>] [--path <glob>] [--exclude-path <glob>] [--retry-from <report.json>] [--fail-on-empty] [--out <file>] [--html <file>] [--progress] [--strict] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|  exportdrift diff <old-contract.json> <new-contract.json> [--direction existing|downstream] [--fail-on-review] [--out <file>] [--html <file>] [--json]
    #|  exportdrift normalize <contract.json> <csv> --out <output.csv> [--extra keep|drop|reject] [--delimiter comma|semicolon|tab] [--default <col=val>] [--line-ending lf|crlf] [--bom] [--strict] [--allow-zero-matches|--no-zero-matches] [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
    #|  exportdrift demo --html <showcase.html> [--title <text>]
    #|Notes: Pass `--option=<value>` for hyphen-prefixed option values, and `--` before hyphen-prefixed positional file names.
    #|For scan and positional normalize, prefix hyphen-leading paths with ./.
    #|Output files (--out, --html, and positional normalize) refuse to overwrite and require a filesystem supporting hard links.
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
    ["demo", .. rest] => run_demo(parse_demo_args(rest))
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
