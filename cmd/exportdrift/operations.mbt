///|
fn scan_csv_directory(
  contract : String,
  directory : String,
  as_json : Bool,
  failures_only~ : Bool = false,
) -> Int32 raise {
  let prepared = read_contract(contract)
  let listing = scan_directory_subset(directory, [], csv_only=true)
  let paths = listing.files
  let problems : Map[String, String] = Map([])
  for problem in listing.scan_errors {
    if problem.path == "." {
      raise CliError(
        "Directory \{Json(directory).stringify()}: \{problem.kind}",
      )
    }
    paths.push(problem.path)
    problems[problem.path] = problem.kind
  }
  paths.sort_by(cli_lex_compare)
  let mut passed = 0
  let mut drift = 0
  let mut errors = 0
  if as_json {
    stdout("{\"files\":[")
  }
  let mut emitted = false
  for path in paths {
    let native = node_join_path(directory, path)
    let problem = problems.get_or_default(path, "")
    let mut report : Json = Json::null()
    let mut error : Json = Json::null()
    let status = try {
      if !problem.is_empty() {
        raise CliError("Entry \{Json(path).stringify()}: \{problem}")
      }
      let header = read_header(native, prepared.separator(), display_path=path)
      let result = prepared.check_header(header)
      if failures_only && result.compatible {
        passed += 1
        continue
      }
      if as_json {
        report = result.to_json()
      } else {
        stdout(terminal_text(Json(path).stringify()))
        print_report(result)
      }
      if result.compatible {
        passed += 1
        "compatible"
      } else {
        drift += 1
        "drift"
      }
    } catch {
      CliError(message) => {
        errors += 1
        error = Json(message)
        if !as_json {
          stdout(terminal_text(Json(path).stringify()) + " [error]")
          stderr(message)
        }
        "error"
      }
    }
    if as_json {
      let item : Json = {
        "path": path,
        "status": status,
        "report": report,
        "error": error,
      }
      stdout((if emitted { "," } else { "" }) + item.stringify())
      emitted = true
    }
  }
  let total = paths.length()
  if as_json {
    let summary : Json = {
      "total": total,
      "compatible": passed,
      "drift": drift,
      "errors": errors,
    }
    stdout("],\"summary\":" + summary.stringify() + "}")
  } else {
    stdout(
      "Total \{total}, compatible \{passed}, drift \{drift}, errors \{errors}",
    )
  }
  if errors > 0 {
    2
  } else if drift > 0 {
    1
  } else {
    0
  }
}

///|
fn compare_bindings(opts : DiffCliOptions) -> Int32 raise {
  let previous = read_contract(opts.old_path)
  let diff = previous.diff(read_contract(opts.new_path))
  let buffer = StringBuilder()
  let rendered = if opts.as_json {
    diff.to_json().stringify(indent=2)
  } else {
    buffer.write_string("Backward compatible: \{diff.backward_compatible}")
    buffer.write_string("\nForward compatible: \{diff.forward_compatible}")
    for change in diff.changes {
      let name = if change.name.is_empty() {
        ""
      } else {
        " " + Json(change.name).stringify()
      }
      let impact = match (change.breaks_backward, change.breaks_forward) {
        (true, true) => "breaks both"
        (true, false) => "breaks backward"
        (false, true) => "breaks forward"
        _ => "compatible"
      }
      let location = match (change.before_index, change.after_index) {
        (Some(i), Some(j)) if i != j => " (column \{i+1} -> \{j+1})"
        (Some(i), _) => " (column \{i+1})"
        (_, Some(j)) => " (column \{j+1})"
        _ => ""
      }
      buffer.write_char('\n')
      buffer.write_string(
        terminal_text(
          "[\{impact}] \{change.code}\{name}\{location}: \{change.before.stringify()} -> \{change.after.stringify()}",
        ),
      )
    }
    buffer.to_string()
  }
  match opts.out_path {
    Some(path) => write_report_safely(path, rendered)
    None => stdout(rendered)
  }
  if opts.html_path is Some(path) {
    write_report_safely(path, diff.format_html())
  }
  if diff.backward_compatible {
    0
  } else {
    1
  }
}

///|
fn check_header_size(
  text : String,
  delimiter : @drift.Delimiter,
) -> Unit raise CliError {
  let length = @drift.header_length(text, delimiter, eof=true) catch {
    e => raise CliError(e.description())
  }
  let end = text.offset_of_nth_char(length).unwrap_or(text.length())
  if length > 65536 || @utf8.encode(text[:end]).length() > 65536 {
    raise CliError("CSV header exceeds 65536 bytes")
  }
}

///|
fn reorder_file(
  contract : String,
  input : String,
  output : String,
) -> Int32 raise {
  let prepared = read_contract(contract)
  let converter = prepared.reorderer(
    header_limit=65536,
    record_limit=16 * 1024 * 1024,
  )
  let mut incompatible = None
  let mut checked = false
  let cancel = @drift.CancellationToken::new()
  let uninstall = node_install_cancel_hook(() => cancel.cancel())
  let error = node_stream_normalize(
    input,
    output,
    () => cancel.is_cancelled(),
    (chunk, eof, write) => {
      let text = converter.feed(chunk, eof~) catch {
        @drift.UnsafeHeader(report) => {
          incompatible = Some(report)
          return "DRIFT"
        }
        @drift.InvalidRecord(n, reason) =>
          return "CSV \{Json(input).stringify()}: record \{n}: \{reason}"
      }
      if text.is_empty() {
        return ""
      }
      if !checked {
        check_header_size(text, prepared.separator()) catch {
          CliError(reason) =>
            return "Output \{Json(output).stringify()}: \{reason}"
        }
        checked = true
      }
      let reason = write(text)
      if reason.is_empty() {
        ""
      } else {
        "Output \{Json(output).stringify()}: \{reason}"
      }
    },
  )
  uninstall()
  if incompatible is Some(report) {
    print_report(report)
    return 1
  }
  if !error.is_empty() {
    raise CliError(
      if error.has_prefix("IO:") {
        error[3:].to_owned()
      } else {
        error
      },
    )
  }
  0
}
