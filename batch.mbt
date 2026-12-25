///|
/// Per-file outcome category for batch inspection.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum BatchStatus {
  Compatible
  Incompatible
  ParseError
  ReadError
}

///|
pub extend BatchStatus with Eq::{equal, not_equal}

///|
pub extend BatchStatus with @debug.Debug::{to_repr}

///|
pub extend BatchStatus with ToJson::{to_json}

///|
pub extend BatchStatus with @json.FromJson::{from_json}

///|
pub fn BatchStatus::label(self : BatchStatus) -> String {
  match self {
    Compatible => "compatible"
    Incompatible => "incompatible"
    ParseError => "parse_error"
    ReadError => "read_error"
  }
}

///|
/// Directory-level scan failure captured before file filtering.
/// Never dropped by extension, file name, or path filter rules.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ScanError {
  path : String
  kind : String
  error : String
}

///|
pub extend ScanError with Eq::{equal, not_equal}

///|
pub extend ScanError with @debug.Debug::{to_repr}

///|
pub extend ScanError with ToJson::{to_json}

///|
pub extend ScanError with @json.FromJson::{from_json}

///|
/// Configuration for batch execution beyond header-level `CheckPolicy`.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct BatchOptions {
  fail_on_empty : Bool
  mode : String
}

///|
pub extend BatchOptions with Eq::{equal, not_equal}

///|
pub extend BatchOptions with @debug.Debug::{to_repr}

///|
pub extend BatchOptions with ToJson::{to_json}

///|
pub extend BatchOptions with @json.FromJson::{from_json}

///|
pub fn BatchOptions::default() -> BatchOptions {
  { fail_on_empty: false, mode: "full", }
}

///|
/// Privacy-safe scope and identity metadata bound to a batch report.
/// Contains no host absolute paths or personal credentials.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct BatchMetadata {
  mode : String
  contract_fingerprint : String
  policy : CheckPolicy
  filter : BatchFilter
  fail_on_empty : Bool
}

///|
pub extend BatchMetadata with Eq::{equal, not_equal}

///|
pub extend BatchMetadata with @debug.Debug::{to_repr}

///|
pub extend BatchMetadata with ToJson::{to_json}

///|
pub extend BatchMetadata with @json.FromJson::{from_json}

///|
/// Input payload supplied by a host loader for a single file in a batch.
pub(all) enum BatchInput {
  Csv(String)
  Header(Array[String])
  ParseFailure(String)
  ReadFailure(String)
}

///|
/// Cooperative cancellation token shared across a batch run.
pub struct CancellationToken {
  mut cancelled : Bool
}

///|
pub fn CancellationToken::new() -> CancellationToken {
  { cancelled: false, }
}

///|
pub fn CancellationToken::cancel(self : CancellationToken) -> Unit {
  self.cancelled = true
}

///|
pub fn CancellationToken::is_cancelled(self : CancellationToken) -> Bool {
  self.cancelled
}

///|
/// Progress notification emitted after each file completes.
#derive(Eq, Debug)
pub(all) struct BatchProgress {
  processed : Int32
  total : Int32
  path : String
  status : BatchStatus
}

///|
pub extend BatchProgress with Eq::{equal, not_equal}

///|
pub extend BatchProgress with @debug.Debug::{to_repr}

///|
/// Isolated result for a single inspected file.
#derive(ToJson)
pub(all) struct BatchFileResult {
  path : String
  status : BatchStatus
  report : Report?
  error : String?
}

///|
pub extend BatchFileResult with ToJson::{to_json}

///|
/// Aggregated counters and completion status for a batch run.
/// Explicitly separates execution completion (`finished`) from scan coverage
/// completeness (`scan_complete`) and overall integrity (`complete`).
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct BatchSummary {
  total_discovered : Int32
  total_selected : Int32
  processed : Int32
  compatible : Int32
  incompatible : Int32
  parse_errors : Int32
  read_errors : Int32
  scan_errors : Int32
  cancelled : Bool
  finished : Bool
  scan_complete : Bool
  complete : Bool
  empty_failed : Bool
  empty_reason : String?
}

///|
pub extend BatchSummary with Eq::{equal, not_equal}

///|
pub extend BatchSummary with @debug.Debug::{to_repr}

///|
pub extend BatchSummary with ToJson::{to_json}

///|
pub extend BatchSummary with @json.FromJson::{from_json}

///|
/// Complete batch inspection report (schema version 2).
#derive(ToJson)
pub(all) struct BatchReport {
  report_version : Int32
  metadata : BatchMetadata
  summary : BatchSummary
  scan_errors : Array[ScanError]
  results : Array[BatchFileResult]
}

///|
pub extend BatchReport with ToJson::{to_json}

///|
/// Returns true only when the batch ran to completion without cancellation,
/// had zero directory scan failures, zero incompatible/parse/read failures,
/// and did not fail the empty-task guard.
pub fn BatchReport::all_compatible(self : BatchReport) -> Bool {
  !self.summary.cancelled &&
  self.summary.finished &&
  self.summary.scan_complete &&
  self.summary.complete &&
  self.summary.scan_errors == 0 &&
  self.summary.incompatible == 0 &&
  self.summary.parse_errors == 0 &&
  self.summary.read_errors == 0 &&
  !self.summary.empty_failed
}

///|
/// Returns true if any file failure, directory scan failure, or empty-task failure occurred.
pub fn BatchReport::has_failures(self : BatchReport) -> Bool {
  self.summary.incompatible > 0 ||
  self.summary.parse_errors > 0 ||
  self.summary.read_errors > 0 ||
  self.summary.scan_errors > 0 ||
  self.summary.empty_failed
}

///|
/// Returns paths of all files that were not compatible (incompatible, parse error,
/// or read error) in stable report order, ready for targeted recheck.
pub fn BatchReport::failed_paths(self : BatchReport) -> Array[String] {
  let out : Array[String] = []
  for item in self.results {
    if !(item.status is Compatible) {
      out.push(item.path)
    }
  }
  out
}

///|
/// Returns relative paths of all directories that failed to scan.
pub fn BatchReport::failed_directories(self : BatchReport) -> Array[String] {
  self.scan_errors.map(fn(e) { e.path })
}

///|
fn lex_compare(a : String, b : String) -> Int32 {
  let ca = a.to_array()
  let cb = b.to_array()
  let len = if ca.length() < cb.length() { ca.length() } else { cb.length() }
  for i = 0; i < len; i = i + 1 {
    let diff = ca[i].to_int() - cb[i].to_int()
    if diff != 0 {
      return diff
    }
  }
  ca.length() - cb.length()
}

///|
fn normalize_scan_errors(raw : Array[ScanError]) -> Array[ScanError] {
  let cleaned : Array[ScanError] = []
  let seen : Map[String, Bool] = Map([])
  for err in raw {
    let norm = if err.path == "." || err.path.is_empty() {
      "."
    } else {
      normalize_batch_path(err.path)
    }
    if !seen.contains(norm) {
      seen[norm] = true
      cleaned.push({ path: norm, kind: err.kind, error: err.error, })
    }
  }
  cleaned.sort_by(fn(a, b) { lex_compare(a.path, b.path) })
  cleaned
}

///|
/// Inspect candidate paths with full control over policy, directory scan errors,
/// empty-task protection, and report metadata.
pub fn PreparedContract::check_batch_with_options(
  self : PreparedContract,
  paths : Array[String],
  loader : (String) -> BatchInput,
  policy~ : CheckPolicy = CheckPolicy::default(),
  filter~ : BatchFilter = BatchFilter::default(),
  scan_errors~ : Array[ScanError] = [],
  options~ : BatchOptions = BatchOptions::default(),
  on_progress~ : (BatchProgress) -> Unit = _ => (),
  cancel~ : CancellationToken = CancellationToken::new(),
) -> BatchReport raise PolicyError {
  policy.validate()
  self.run_batch_internal(
    paths, loader, policy, true, filter, scan_errors, options, on_progress, cancel,
  )
}

///|
/// Inspect a collection of candidate file paths using a prepared contract and
/// an explicit validation policy (validates policy thresholds upfront).
pub fn PreparedContract::check_batch_with_policy(
  self : PreparedContract,
  paths : Array[String],
  loader : (String) -> BatchInput,
  policy : CheckPolicy,
  filter~ : BatchFilter = BatchFilter::default(),
  on_progress~ : (BatchProgress) -> Unit = _ => (),
  cancel~ : CancellationToken = CancellationToken::new(),
) -> BatchReport raise PolicyError {
  policy.validate()
  self.run_batch_internal(
    paths,
    loader,
    policy,
    true,
    filter,
    [],
    BatchOptions::default(),
    on_progress,
    cancel,
  )
}

///|
/// Recheck only the failed files from a previous batch report with an explicit policy.
pub fn PreparedContract::recheck_failed_with_policy(
  self : PreparedContract,
  previous : BatchReport,
  loader : (String) -> BatchInput,
  policy : CheckPolicy,
  on_progress~ : (BatchProgress) -> Unit = _ => (),
  cancel~ : CancellationToken = CancellationToken::new(),
) -> BatchReport raise PolicyError {
  policy.validate()
  self.retry_files(previous, loader, policy, on_progress, cancel)
}

///|
/// Inspect a collection of candidate file paths using a prepared contract.
/// Per-file read or parse failures are isolated and recorded without aborting
/// the remaining files. Cooperative cancellation stops cleanly and marks the
/// report incomplete so callers never mistake a partial run for success.
pub fn PreparedContract::check_batch(
  self : PreparedContract,
  paths : Array[String],
  loader : (String) -> BatchInput,
  filter~ : BatchFilter = BatchFilter::default(),
  on_progress~ : (BatchProgress) -> Unit = _ => (),
  cancel~ : CancellationToken = CancellationToken::new(),
) -> BatchReport {
  self.run_batch_internal(
    paths,
    loader,
    CheckPolicy::default(),
    false,
    filter,
    [],
    BatchOptions::default(),
    on_progress,
    cancel,
  )
}

///|
/// Recheck only the failed files from a previous batch report without applying
/// directory filters a second time. Keep the original policy unless explicitly
/// overridden with recheck_failed_with_policy. Cancelled, unfinished and
/// empty-failed reports are returned unchanged and require a full scan.
pub fn PreparedContract::recheck_failed(
  self : PreparedContract,
  previous : BatchReport,
  loader : (String) -> BatchInput,
  on_progress~ : (BatchProgress) -> Unit = _ => (),
  cancel~ : CancellationToken = CancellationToken::new(),
) -> BatchReport {
  self.retry_files(
    previous,
    loader,
    previous.metadata.policy,
    on_progress,
    cancel,
  )
}

///|
fn PreparedContract::run_batch_internal(
  self : PreparedContract,
  paths : Array[String],
  loader : (String) -> BatchInput,
  policy : CheckPolicy,
  use_policy : Bool,
  filter : BatchFilter,
  raw_scan_errors : Array[ScanError],
  options : BatchOptions,
  on_progress : (BatchProgress) -> Unit,
  cancel : CancellationToken,
) -> BatchReport {
  // Capture selection before a loader or progress callback can change it.
  let filter = filter.snapshot()
  let scan_errors = normalize_scan_errors(raw_scan_errors)
  let selected : Array[String] = []
  let mut any_matching_ext = false
  let matcher = filter.compile()
  for path in paths {
    match matcher.select_path(path) {
      ExtensionMismatch => continue
      FilteredOut => ()
      Selected => selected.push(path)
    }
    any_matching_ext = true
  }
  let total_discovered = paths.length()
  let total_selected = selected.length()
  let results : Array[BatchFileResult] = []
  let mut compatible = 0
  let mut incompatible = 0
  let mut parse_errors = 0
  let mut read_errors = 0
  let mut cancelled = cancel.is_cancelled()

  fn evaluate_header(header : Array[String]) -> Report {
    if use_policy {
      self.check_header_with_policy(header, policy) catch {
        _ => self.check_header(header)
      }
    } else {
      self.check_header(header)
    }
  }

  if !cancelled {
    for path in selected {
      if cancel.is_cancelled() {
        cancelled = true
        break
      }
      let item = match loader(path) {
        ReadFailure(message) => {
          read_errors += 1
          { path, status: ReadError, report: None, error: Some(message), }
        }
        ParseFailure(message) => {
          parse_errors += 1
          { path, status: ParseError, report: None, error: Some(message), }
        }
        Header(header) => {
          let report = evaluate_header(header)
          if report.compatible {
            compatible += 1
            { path, status: Compatible, report: Some(report), error: None, }
          } else {
            incompatible += 1
            { path, status: Incompatible, report: Some(report), error: None, }
          }
        }
        Csv(csv) => {
          let parsed : Result[Array[String], HeaderError] = Ok(
            parse_header(csv, self.separator()),
          ) catch {
            error => Err(error)
          }
          match parsed {
            Ok(header) => {
              let report = evaluate_header(header)
              if report.compatible {
                compatible += 1
                { path, status: Compatible, report: Some(report), error: None, }
              } else {
                incompatible += 1
                {
                  path,
                  status: Incompatible,
                  report: Some(report),
                  error: None,
                }
              }
            }
            Err(error) => {
              parse_errors += 1
              {
                path,
                status: ParseError,
                report: None,
                error: Some(error.description()),
              }
            }
          }
        }
      }
      results.push(item)
      on_progress({
        processed: results.length(),
        total: total_selected,
        path,
        status: item.status,
      })
      if cancel.is_cancelled() {
        cancelled = true
        break
      }
    }
  }

  let effective_fail_on_empty = options.fail_on_empty || policy.strict
  let finished = !cancelled && results.length() == total_selected
  let scan_complete = !cancelled && scan_errors.is_empty()
  let complete = finished && scan_complete
  let empty_reason : String? = if cancelled || total_selected > 0 {
    None
  } else if !scan_errors.is_empty() {
    Some("scan_failed")
  } else if total_discovered == 0 {
    Some("empty_directory")
  } else if !any_matching_ext {
    Some("no_matching_files")
  } else {
    Some("all_filtered_out")
  }
  let empty_failed = !cancelled &&
    total_selected == 0 &&
    effective_fail_on_empty &&
    scan_errors.is_empty()

  {
    report_version: 2,
    metadata: {
      mode: options.mode,
      contract_fingerprint: self.fingerprint(),
      policy,
      filter,
      fail_on_empty: effective_fail_on_empty,
    },
    summary: {
      total_discovered,
      total_selected,
      processed: results.length(),
      compatible,
      incompatible,
      parse_errors,
      read_errors,
      scan_errors: scan_errors.length(),
      cancelled,
      finished,
      scan_complete,
      complete,
      empty_failed,
      empty_reason,
    },
    scan_errors,
    results,
  }
}

///|
/// Render a human-readable batch summary grouped by status.
pub fn BatchReport::format_text(self : BatchReport) -> String {
  let s = self.summary
  let is_retry = self.metadata.mode == "retry"
  let scope_tag = if is_retry { "Batch retry" } else { "Batch inspection" }
  let buf = StringBuilder()
  if s.cancelled || !s.finished {
    buf.write_string("\{scope_tag} CANCELLED (incomplete)\n")
  } else if !s.scan_complete || s.scan_errors > 0 {
    buf.write_string("\{scope_tag} INCOMPLETE (directory scan errors)\n")
  } else if s.empty_failed {
    let why = match s.empty_reason {
      Some(r) => r
      None => "empty"
    }
    buf.write_string(
      "\{scope_tag} FAILED (no files selected: \{report_line(why)})\n",
    )
  } else if self.all_compatible() {
    if s.total_selected == 0 {
      let why = match s.empty_reason {
        Some(r) => r
        None => "empty"
      }
      buf.write_string(
        "\{scope_tag} COMPLETED (0 files selected: \{report_line(why)})\n",
      )
    } else if is_retry {
      buf.write_string(
        "Batch retry PASSED (failed subset only; does not replace full directory scan)\n",
      )
    } else {
      buf.write_string("Batch inspection PASSED (all compatible)\n")
    }
  } else {
    buf.write_string("\{scope_tag} FAILED\n")
  }
  buf.write_string(
    "Summary: discovered=\{s.total_discovered}, selected=\{s.total_selected}, processed=\{s.processed}, compatible=\{s.compatible}, incompatible=\{s.incompatible}, parse_error=\{s.parse_errors}, read_error=\{s.read_errors}, scan_error=\{s.scan_errors}, complete=\{s.complete}",
  )
  if !self.scan_errors.is_empty() {
    buf.write_string("\n\n[DirectoryScanError] (\{self.scan_errors.length()})")
    for err in self.scan_errors {
      buf.write_string(
        "\n  - \{report_line(err.path)} [\{report_line(err.kind)}]: \{report_line(err.error)}",
      )
    }
  }
  let groups : Array[(String, BatchStatus)] = [
    ("Compatible", Compatible),
    ("Incompatible", Incompatible),
    ("ParseError", ParseError),
    ("ReadError", ReadError),
  ]
  for pair in groups {
    let (heading, target) = pair
    let matched = self.results.filter(fn(item) { item.status == target })
    if matched.is_empty() {
      continue
    }
    buf.write_string("\n\n[\{heading}] (\{matched.length()})")
    for item in matched {
      buf.write_string("\n  - \{report_line(item.path)}")
      match item.status {
        Compatible => ()
        Incompatible =>
          if item.report is Some(report) {
            let codes = report.issues
              .filter(fn(issue) { issue.blocking })
              .map(fn(issue) { issue.code })
            if !codes.is_empty() {
              buf.write_string(": " + report_line(codes.join(", ")))
            }
          }
        ParseError | ReadError =>
          if item.error is Some(msg) {
            buf.write_string(": \{report_line(msg)}")
          }
      }
    }
  }
  buf.to_string()
}

///|
fn PreparedContract::retry_files(
  self : PreparedContract,
  previous : BatchReport,
  loader : (String) -> BatchInput,
  policy : CheckPolicy,
  on_progress : (BatchProgress) -> Unit,
  cancel : CancellationToken,
) -> BatchReport {
  // Unvisited paths and failed empty selections require a new full scan.
  if previous.summary.cancelled ||
    !previous.summary.finished ||
    previous.summary.empty_failed {
    return previous
  }
  let original_filter = previous.metadata.filter.snapshot()
  let pass_all = { ..BatchFilter::default(), extensions: [], }
  let retry = self.run_batch_internal(
    previous.failed_paths(),
    loader,
    policy,
    true,
    pass_all,
    previous.scan_errors,
    { fail_on_empty: previous.metadata.fail_on_empty, mode: "retry", },
    on_progress,
    cancel,
  )
  // A later directory rescan must still apply the original selection.
  { ..retry, metadata: { ..retry.metadata, filter: original_filter, }, }
}
