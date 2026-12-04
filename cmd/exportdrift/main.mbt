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
fn write_snapshot(path : String, delimiter : @drift.Delimiter) -> Int raise {
  let header = read_header(path, delimiter)
  println(@drift.snapshot_header(header, delimiter).to_json().stringify(indent=2))
  0
}

///|
fn usage() -> Unit {
  println("Usage:")
  println("  exportdrift snapshot <csv> [comma|semicolon|tab]")
}

///|
fn run(args : Array[String]) -> Int raise {
  match args[:] {
    ["snapshot", csv] => write_snapshot(csv, @drift.Comma)
    ["snapshot", csv, delimiter] => write_snapshot(csv, delimiter_named(delimiter))
    ["--help"] | ["-h"] => {
      usage()
      0
    }
    _ => {
      usage()
      2
    }
  }
}

///|
fn main {
  let code = try {
    let args : Array[String] = @json.from_json(@json.parse(node_args()))
    run(args)
  } catch {
    CliError(message) => {
      stderr(message)
      2
    }
    error => {
      stderr(error.to_string())
      2
    }
  }
  exit_with(code)
}
