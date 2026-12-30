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
  html_path : String?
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
  let mut html_path : String? = None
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
  require_non_empty_positional(positional[0], "contract path")
  require_non_empty_positional(positional[1], "directory path")
  if retry_from is Some(_) && has_explicit_filter {
    raise CliError(
      "conflicting options: --retry-from cannot be combined with explicit filter options (--ext, --name, --exclude-name, --path, --exclude-path)",
    )
  }
  if out_path is Some(o) && html_path is Some(h) && o == h {
    raise CliError(
      "conflicting options: --out and --html must point to different files",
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
    html_path,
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
  let mut batch_opts = @drift.BatchOptions::default()
  let (paths, filter) = match opts.retry_from {
    Some(report_path) => {
      let (plan, retry_opts) = read_retry_plan(
        report_path,
        contract,
        opts.policy,
        opts.policy.strict,
        fail_on_empty=Some(opts.fail_on_empty || opts.policy.strict),
      )
      batch_opts = retry_opts
      // Select once after merging so discovery counts and empty reasons
      // include files excluded by the original filter. Legacy file-only
      // reports have no filter and can list non-CSV paths.
      let effective_filter = match plan.filter {
        Some(f) => f
        None => { ..@drift.BatchFilter::default(), extensions: [], }
      }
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
          if !seen_paths.contains(p) {
            seen_paths[p] = true
            combined.push(p)
          }
        }
        // Confirm target root directory exists without scanning unrelated subdirectories.
      } else if verify_directory_root(opts.dir_path) is Some(root_err) {
        scan_errors = [root_err]
      }
      combined.sort_by(cli_lex_compare)
      (combined, effective_filter)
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

  if opts.fail_on_empty {
    batch_opts = { ..batch_opts, fail_on_empty: true, }
  }
  let uninstall = node_install_cancel_hook(() => cancel.cancel())
  let report = contract.check_batch_with_options(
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
        stderr(
          "[\{ev.processed}/\{ev.total}] \{ev.status.label()} \{path_for_text(ev.path)}",
        )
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
  if opts.html_path is Some(target) {
    write_report_safely(target, report.format_html())
  }
  if report.all_compatible() {
    0
  } else {
    1
  }
}
