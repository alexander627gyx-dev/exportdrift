///|
/// File filtering rules for batch CSV inspection.
/// Extensions are matched case-insensitively; name and path patterns support
/// `*`, `?`, and (for paths) `**` across directories using DP without backtracking.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct BatchFilter {
  extensions : Array[String]
  include_names : Array[String]
  exclude_names : Array[String]
  include_paths : Array[String]
  exclude_paths : Array[String]
}

///|
pub extend BatchFilter with Eq::{equal, not_equal}

///|
pub extend BatchFilter with @debug.Debug::{to_repr}

///|
pub extend BatchFilter with ToJson::{to_json}

///|
pub extend BatchFilter with @json.FromJson::{from_json}

///|
/// Default filter selects `.csv` files without extra include/exclude globs.
pub fn BatchFilter::default() -> BatchFilter {
  {
    extensions: [".csv"],
    include_names: [],
    exclude_names: [],
    include_paths: [],
    exclude_paths: [],
  }
}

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
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct BatchSummary {
  total_discovered : Int32
  total_selected : Int32
  processed : Int32
  compatible : Int32
  incompatible : Int32
  parse_errors : Int32
  read_errors : Int32
  cancelled : Bool
  complete : Bool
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
/// Complete batch inspection report.
#derive(ToJson)
pub(all) struct BatchReport {
  summary : BatchSummary
  results : Array[BatchFileResult]
}

///|
pub extend BatchReport with ToJson::{to_json}

///|
/// Returns true only when the batch ran to completion without cancellation
/// and every inspected file was compatible with the contract.
pub fn BatchReport::all_compatible(self : BatchReport) -> Bool {
  !self.summary.cancelled &&
  self.summary.complete &&
  self.summary.incompatible == 0 &&
  self.summary.parse_errors == 0 &&
  self.summary.read_errors == 0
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
/// Extract failed file paths from a previously serialized batch JSON report.
pub fn extract_failed_paths(report_json : String) -> Array[String] raise {
  let content = if report_json.has_prefix("\u{feff}") {
    report_json[1:]
  } else {
    report_json[:]
  }
  let parsed = @json.parse(content, reject_duplicate_keys=true)
  guard parsed is Object(root) else {
    raise InvalidContract("batch report root must be a JSON object")
  }
  guard root.get("results") is Some(Array(entries)) else {
    raise InvalidContract("batch report is missing a results array")
  }
  let paths : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for entry in entries {
    guard entry is Object(obj) else {
      raise InvalidContract("each batch result entry must be a JSON object")
    }
    guard obj.get("path") is Some(String(path)) else {
      raise InvalidContract(
        "batch result entry is missing string field \"path\"",
      )
    }
    guard obj.get("status") is Some(String(status)) else {
      raise InvalidContract(
        "batch result entry is missing string field \"status\"",
      )
    }
    let failed = match status {
      "Compatible" | "compatible" => false
      "Incompatible"
      | "incompatible"
      | "ParseError"
      | "parse_error"
      | "ReadError"
      | "read_error" => true
      other =>
        raise InvalidContract(
          "unknown batch result status: \{Json(other).stringify()}",
        )
    }
    if failed && !seen.contains(path) {
      seen[path] = true
      paths.push(path)
    }
  }
  paths
}

///|
fn ascii_lower(ch : Char) -> Char {
  if ch >= 'A' && ch <= 'Z' {
    Int32::unsafe_to_char(ch.to_int() + 32)
  } else {
    ch
  }
}

///|
fn to_ascii_lowercase(text : String) -> String {
  let buf = StringBuilder()
  for ch in text {
    buf.write_char(ascii_lower(ch))
  }
  buf.to_string()
}

///|
/// Normalize separators to POSIX `/` and drop leading `./` prefixes for matching.
pub fn normalize_batch_path(path : String) -> String {
  let replaced = StringBuilder()
  let mut prev_slash = false
  for ch in path {
    let c = if ch == '\\' { '/' } else { ch }
    if c == '/' {
      if !prev_slash {
        replaced.write_char('/')
        prev_slash = true
      }
    } else {
      replaced.write_char(c)
      prev_slash = false
    }
  }
  let mut text = replaced.to_string()
  while text.has_prefix("./") {
    text = text[2:].to_owned()
  }
  while text.has_prefix("/") {
    text = text[1:].to_owned()
  }
  text
}

///|
fn split_path_segments(path : String) -> Array[String] {
  let normalized = normalize_batch_path(path)
  if normalized.is_empty() {
    return []
  }
  let segments : Array[String] = []
  let buf = StringBuilder()
  for ch in normalized {
    if ch == '/' {
      let seg = buf.to_string()
      if !seg.is_empty() {
        segments.push(seg)
      }
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  let tail = buf.to_string()
  if !tail.is_empty() {
    segments.push(tail)
  }
  segments
}

///|
/// Polynomial-time single-segment glob matching (`*` and `?`, no backtracking).
fn match_segment_glob(pattern : String, text : String) -> Bool {
  let pat = pattern.to_array()
  let chars = text.to_array()
  let m = pat.length()
  let mut dp = FixedArray::make(m + 1, false)
  dp[0] = true
  for j = 0; j < m; j = j + 1 {
    if dp[j] && pat[j] == '*' {
      dp[j + 1] = true
    }
  }
  for ch in chars {
    let next = FixedArray::make(m + 1, false)
    for j = 0; j < m; j = j + 1 {
      if !dp[j] {
        continue
      }
      if pat[j] == '*' {
        next[j] = true
      } else if pat[j] == '?' || pat[j] == ch {
        next[j + 1] = true
      }
    }
    for j = 0; j < m; j = j + 1 {
      if next[j] && pat[j] == '*' {
        next[j + 1] = true
      }
    }
    dp = next
  }
  dp[m]
}

///|
/// Polynomial-time path glob matching supporting `*`, `?`, and `**` across directories.
fn match_path_glob(pattern : String, path : String) -> Bool {
  let pat_segs = split_path_segments(pattern)
  let path_segs = split_path_segments(path)
  let m = pat_segs.length()
  let mut dp = FixedArray::make(m + 1, false)
  dp[0] = true
  for j = 0; j < m; j = j + 1 {
    if dp[j] && pat_segs[j] == "**" {
      dp[j + 1] = true
    }
  }
  for seg in path_segs {
    let next = FixedArray::make(m + 1, false)
    for j = 0; j < m; j = j + 1 {
      if !dp[j] {
        continue
      }
      if pat_segs[j] == "**" {
        next[j] = true
      } else if match_segment_glob(pat_segs[j], seg) {
        next[j + 1] = true
      }
    }
    for j = 0; j < m; j = j + 1 {
      if next[j] && pat_segs[j] == "**" {
        next[j + 1] = true
      }
    }
    dp = next
  }
  dp[m]
}

///|
fn has_matching_extension(
  file_name : String,
  extensions : Array[String],
) -> Bool {
  if extensions.is_empty() {
    return true
  }
  let lowered = to_ascii_lowercase(file_name)
  for raw_ext in extensions {
    if raw_ext.is_empty() {
      continue
    }
    let normalized = to_ascii_lowercase(
      if raw_ext.has_prefix(".") {
        raw_ext
      } else {
        "." + raw_ext
      },
    )
    if lowered.has_suffix(normalized) {
      return true
    }
  }
  false
}

///|
/// Check whether a candidate relative path satisfies all filter criteria.
pub fn BatchFilter::matches_path(self : BatchFilter, path : String) -> Bool {
  let normalized = normalize_batch_path(path)
  let segs = split_path_segments(normalized)
  if segs.is_empty() {
    return false
  }
  let file_name = segs[segs.length() - 1]
  if !has_matching_extension(file_name, self.extensions) {
    return false
  }
  if !self.include_names.is_empty() &&
    !self.include_names.any(fn(pat) { match_segment_glob(pat, file_name) }) {
    return false
  }
  if self.exclude_names.any(fn(pat) { match_segment_glob(pat, file_name) }) {
    return false
  }
  if !self.include_paths.is_empty() &&
    !self.include_paths.any(fn(pat) { match_path_glob(pat, normalized) }) {
    return false
  }
  if self.exclude_paths.any(fn(pat) { match_path_glob(pat, normalized) }) {
    return false
  }
  true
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
    Some(policy),
    filter,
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
  let failed = previous.failed_paths()
  let pass_all : BatchFilter = {
    extensions: [],
    include_names: [],
    exclude_names: [],
    include_paths: [],
    exclude_paths: [],
  }
  self.check_batch_with_policy(
    failed,
    loader,
    policy,
    filter=pass_all,
    on_progress~,
    cancel~,
  )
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
  self.run_batch_internal(paths, loader, None, filter, on_progress, cancel)
}

///|
fn PreparedContract::run_batch_internal(
  self : PreparedContract,
  paths : Array[String],
  loader : (String) -> BatchInput,
  policy : CheckPolicy?,
  filter : BatchFilter,
  on_progress : (BatchProgress) -> Unit,
  cancel : CancellationToken,
) -> BatchReport {
  let selected : Array[String] = []
  for path in paths {
    if filter.matches_path(path) {
      selected.push(path)
    }
  }
  let total_discovered = paths.length()
  let total_selected = selected.length()
  let results : Array[BatchFileResult] = []
  let mut compatible = 0
  let mut incompatible = 0
  let mut parse_errors = 0
  let mut read_errors = 0
  let mut cancelled = false

  fn evaluate_header(header : Array[String]) -> Report {
    match policy {
      Some(p) =>
        // Policy has already been validated before starting the loop.
        self.check_header_with_policy(header, p) catch {
          _ => self.check_header(header)
        }
      None => self.check_header(header)
    }
  }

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
              { path, status: Incompatible, report: Some(report), error: None, }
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

  let complete = !cancelled && results.length() == total_selected
  {
    summary: {
      total_discovered,
      total_selected,
      processed: results.length(),
      compatible,
      incompatible,
      parse_errors,
      read_errors,
      cancelled,
      complete,
    },
    results,
  }
}

///|
/// Recheck only the failed files from a previous batch report without applying
/// directory filters a second time.
pub fn PreparedContract::recheck_failed(
  self : PreparedContract,
  previous : BatchReport,
  loader : (String) -> BatchInput,
  on_progress~ : (BatchProgress) -> Unit = _ => (),
  cancel~ : CancellationToken = CancellationToken::new(),
) -> BatchReport {
  let failed = previous.failed_paths()
  let pass_all : BatchFilter = {
    extensions: [],
    include_names: [],
    exclude_names: [],
    include_paths: [],
    exclude_paths: [],
  }
  self.check_batch(failed, loader, filter=pass_all, on_progress~, cancel~)
}

///|
/// Render a human-readable batch summary grouped by status.
pub fn BatchReport::format_text(self : BatchReport) -> String {
  let s = self.summary
  let buf = StringBuilder()
  if s.cancelled || !s.complete {
    buf.write_string("Batch inspection CANCELLED (incomplete)\n")
  } else if self.all_compatible() {
    buf.write_string("Batch inspection PASSED (all compatible)\n")
  } else {
    buf.write_string("Batch inspection FAILED\n")
  }
  buf.write_string(
    "Summary: discovered=\{s.total_discovered}, selected=\{s.total_selected}, processed=\{s.processed}, compatible=\{s.compatible}, incompatible=\{s.incompatible}, parse_error=\{s.parse_errors}, read_error=\{s.read_errors}",
  )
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
      buf.write_string("\n  - \{item.path}")
      match item.status {
        Compatible => ()
        Incompatible =>
          if item.report is Some(report) {
            let codes = report.issues
              .filter(fn(issue) { issue.blocking })
              .map(fn(issue) { issue.code })
            if !codes.is_empty() {
              buf.write_string(": " + codes.join(", "))
            }
          }
        ParseError | ReadError =>
          if item.error is Some(msg) {
            buf.write_string(": \{msg}")
          }
      }
    }
  }
  buf.to_string()
}
