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
/// Validated retry plan parsed from a historical batch JSON report.
#derive(Eq, Debug)
pub(all) struct RetryPlan {
  report_version : Int32
  is_legacy : Bool
  source_mode : String
  failed_files : Array[String]
  failed_dirs : Array[String]
  filter : BatchFilter?
  warnings : Array[String]
}

///|
pub extend RetryPlan with Eq::{equal, not_equal}

///|
pub extend RetryPlan with @debug.Debug::{to_repr}

///|
/// Structured error raised when a historical batch report cannot safely drive a retry.
pub suberror RetryReportError {
  InvalidRetryReport(String)
}

///|
pub fn RetryReportError::description(self : RetryReportError) -> String {
  match self {
    InvalidRetryReport(msg) => msg
  }
}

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
/// Validate that a report path is strictly relative and cannot escape the root directory.
/// Allows `"."` only when `allow_root_dot` is true (for root directory scan errors).
pub fn validate_report_relative_path(
  raw : String,
  allow_root_dot~ : Bool = false,
) -> String raise RetryReportError {
  if raw.is_empty() {
    raise InvalidRetryReport("report contains an empty path")
  }
  if raw.contains("\u{0000}") {
    raise InvalidRetryReport("report path contains NUL byte")
  }
  if raw.has_prefix("/") || raw.has_prefix("\\") {
    raise InvalidRetryReport(
      "report path must be relative (rejected absolute path \{Json(raw).stringify()})",
    )
  }
  let chars = raw.to_array()
  if chars.length() >= 2 && chars[1] == ':' {
    let drive = ascii_lower(chars[0])
    if drive >= 'a' && drive <= 'z' {
      raise InvalidRetryReport(
        "report path must be relative (rejected drive-qualified path \{Json(raw).stringify()})",
      )
    }
  }
  let normalized = normalize_batch_path(raw)
  if normalized == "." {
    if allow_root_dot {
      return "."
    }
    raise InvalidRetryReport("report file path must not be \".\"")
  }
  let segs = split_path_segments(normalized)
  if segs.is_empty() {
    raise InvalidRetryReport(
      "report path resolves to empty path: \{Json(raw).stringify()}",
    )
  }
  for seg in segs {
    if seg == ".." || seg == "." {
      raise InvalidRetryReport(
        "report path escapes root directory: \{Json(raw).stringify()}",
      )
    }
  }
  segs.join("/")
}

///|
fn json_int_field(
  obj : Map[String, Json],
  name : String,
  context : String,
) -> Int32 raise RetryReportError {
  guard obj.get(name) is Some(val) else {
    raise InvalidRetryReport("\{context} is missing integer field \"\{name}\"")
  }
  let n : Int32 = @json.from_json(val) catch {
    _ => raise InvalidRetryReport("\{context}.\{name} must be an integer")
  }
  if n < 0 {
    raise InvalidRetryReport("\{context}.\{name} must be non-negative")
  }
  n
}

///|
fn json_bool_field(
  obj : Map[String, Json],
  name : String,
  context : String,
) -> Bool raise RetryReportError {
  guard obj.get(name) is Some(True) || obj.get(name) is Some(False) else {
    raise InvalidRetryReport("\{context} is missing boolean field \"\{name}\"")
  }
  obj.get(name) is Some(True)
}

///|
/// Parse and thoroughly verify a historical batch JSON report before retrying.
/// Checks schema version, completion/cancellation flags, summary-vs-results count
/// consistency, duplicate paths, safe relative path bounds, and (for v2 reports)
/// contract fingerprint and policy binding.
pub fn parse_retry_report(
  report_json : String,
  current_contract : PreparedContract,
  current_policy~ : CheckPolicy? = None,
  current_fail_on_empty~ : Bool? = None,
  strict_binding~ : Bool = false,
) -> RetryPlan raise RetryReportError {
  let content = if report_json.has_prefix("\u{feff}") {
    report_json[1:]
  } else {
    report_json[:]
  }
  let parsed = @json.parse(content, reject_duplicate_keys=true) catch {
    err => raise InvalidRetryReport("malformed JSON report: \{err.to_string()}")
  }
  guard parsed is Object(root) else {
    raise InvalidRetryReport("batch report root must be a JSON object")
  }

  let (report_version, is_legacy) = match root.get("report_version") {
    None => (1, true)
    Some(v) => {
      let ver : Int32 = @json.from_json(v) catch {
        _ => raise InvalidRetryReport("report_version must be an integer")
      }
      if ver == 1 {
        (1, true)
      } else if ver == 2 {
        (2, false)
      } else {
        raise InvalidRetryReport(
          "unsupported batch report_version \{ver} (expected 1 or 2)",
        )
      }
    }
  }

  guard root.get("summary") is Some(Object(summary_obj)) else {
    raise InvalidRetryReport("batch report is missing a summary object")
  }
  guard root.get("results") is Some(Array(entries)) else {
    raise InvalidRetryReport("batch report is missing a results array")
  }

  let total_discovered = json_int_field(
    summary_obj, "total_discovered", "summary",
  )
  let total_selected = json_int_field(summary_obj, "total_selected", "summary")
  let processed = json_int_field(summary_obj, "processed", "summary")
  let sum_compatible = json_int_field(summary_obj, "compatible", "summary")
  let sum_incompatible = json_int_field(summary_obj, "incompatible", "summary")
  let sum_parse_errors = json_int_field(summary_obj, "parse_errors", "summary")
  let sum_read_errors = json_int_field(summary_obj, "read_errors", "summary")
  let cancelled = json_bool_field(summary_obj, "cancelled", "summary")
  let complete = json_bool_field(summary_obj, "complete", "summary")

  let sum_scan_errors = if is_legacy {
    0
  } else {
    json_int_field(summary_obj, "scan_errors", "summary")
  }
  let finished = if is_legacy {
    !cancelled && processed == total_selected
  } else {
    json_bool_field(summary_obj, "finished", "summary")
  }
  let scan_complete = if is_legacy {
    !cancelled
  } else {
    json_bool_field(summary_obj, "scan_complete", "summary")
  }

  if cancelled {
    raise InvalidRetryReport(
      "historical batch report was cancelled; run a full batch inspection instead of retrying",
    )
  }
  if !finished {
    raise InvalidRetryReport(
      "historical batch report did not finish execution; run a full batch inspection instead",
    )
  }
  if total_selected > total_discovered {
    raise InvalidRetryReport(
      "inconsistent summary: total_selected (\{total_selected}) exceeds total_discovered (\{total_discovered})",
    )
  }
  if processed != total_selected {
    raise InvalidRetryReport(
      "incomplete historical batch report: processed (\{processed}) != total_selected (\{total_selected})",
    )
  }
  if processed != entries.length() {
    raise InvalidRetryReport(
      "corrupted batch report: summary.processed (\{processed}) != results.length (\{entries.length()})",
    )
  }

  // Validate scan_errors array consistency.
  let failed_dirs : Array[String] = []
  let seen_dirs : Map[String, Bool] = Map([])
  match root.get("scan_errors") {
    None =>
      if !is_legacy || sum_scan_errors > 0 {
        raise InvalidRetryReport(
          "batch report is missing scan_errors array matching summary",
        )
      }
    Some(Array(scan_list)) => {
      if scan_list.length() != sum_scan_errors {
        raise InvalidRetryReport(
          "corrupted batch report: summary.scan_errors (\{sum_scan_errors}) != scan_errors.length (\{scan_list.length()})",
        )
      }
      for item in scan_list {
        guard item is Object(obj) else {
          raise InvalidRetryReport(
            "each scan_errors entry must be a JSON object",
          )
        }
        guard obj.get("path") is Some(String(raw_dir)) else {
          raise InvalidRetryReport(
            "scan_errors entry is missing string field \"path\"",
          )
        }
        guard obj.get("error") is Some(String(_)) else {
          raise InvalidRetryReport(
            "scan_errors entry is missing string field \"error\"",
          )
        }
        let safe_dir = validate_report_relative_path(
          raw_dir,
          allow_root_dot=true,
        )
        if seen_dirs.contains(safe_dir) {
          raise InvalidRetryReport(
            "duplicate directory path in scan_errors: \{Json(safe_dir).stringify()}",
          )
        }
        seen_dirs[safe_dir] = true
        failed_dirs.push(safe_dir)
      }
    }
    Some(_) =>
      raise InvalidRetryReport("batch report scan_errors must be an array")
  }

  if scan_complete != failed_dirs.is_empty() {
    raise InvalidRetryReport(
      "contradictory summary: scan_complete=\{scan_complete} does not match scan_errors count (\{failed_dirs.length()})",
    )
  }
  if !complete && failed_dirs.is_empty() {
    raise InvalidRetryReport(
      "historical batch report is marked incomplete with no recorded directory scan failures; run a full batch inspection instead",
    )
  }

  // Validate every result entry and cross-check every status counter.
  let failed_files : Array[String] = []
  let seen_files : Map[String, Bool] = Map([])
  let mut obs_compatible = 0
  let mut obs_incompatible = 0
  let mut obs_parse = 0
  let mut obs_read = 0
  for entry in entries {
    guard entry is Object(obj) else {
      raise InvalidRetryReport("each batch result entry must be a JSON object")
    }
    guard obj.get("path") is Some(String(raw_path)) else {
      raise InvalidRetryReport(
        "batch result entry is missing string field \"path\"",
      )
    }
    guard obj.get("status") is Some(String(status)) else {
      raise InvalidRetryReport(
        "batch result entry is missing string field \"status\"",
      )
    }
    let safe_path = validate_report_relative_path(raw_path)
    if seen_files.contains(safe_path) {
      raise InvalidRetryReport(
        "duplicate file path in batch report results: \{Json(safe_path).stringify()}",
      )
    }
    seen_files[safe_path] = true
    match status {
      "Compatible" | "compatible" => obs_compatible += 1
      "Incompatible" | "incompatible" => {
        obs_incompatible += 1
        failed_files.push(safe_path)
      }
      "ParseError" | "parse_error" => {
        obs_parse += 1
        failed_files.push(safe_path)
      }
      "ReadError" | "read_error" => {
        obs_read += 1
        failed_files.push(safe_path)
      }
      other =>
        raise InvalidRetryReport(
          "unknown batch result status: \{Json(other).stringify()}",
        )
    }
  }
  if obs_compatible != sum_compatible ||
    obs_incompatible != sum_incompatible ||
    obs_parse != sum_parse_errors ||
    obs_read != sum_read_errors {
    raise InvalidRetryReport(
      "corrupted batch report: summary status counts do not match actual results array",
    )
  }

  let warnings : Array[String] = []
  let mut source_mode = "full"
  let mut saved_filter : BatchFilter? = None
  if is_legacy {
    if strict_binding {
      raise InvalidRetryReport(
        "legacy batch report lacks contract fingerprint and policy binding; run a full batch inspection under strict mode",
      )
    }
    warnings.push(
      "legacy batch report has no contract fingerprint or policy metadata; retry results verify listed failed files only and do not establish full-directory compliance",
    )
  } else {
    guard root.get("metadata") is Some(meta_json) else {
      raise InvalidRetryReport("v2 batch report is missing metadata object")
    }
    let meta : BatchMetadata = @json.from_json(meta_json) catch {
      err =>
        raise InvalidRetryReport(
          "invalid batch report metadata: \{err.to_string()}",
        )
    }
    source_mode = meta.mode
    saved_filter = Some(meta.filter)
    let current_fp = current_contract.fingerprint()
    if meta.contract_fingerprint != current_fp {
      raise InvalidRetryReport(
        "contract changed since historical batch report (expected fingerprint \{meta.contract_fingerprint}, got \{current_fp}); run a full batch inspection instead",
      )
    }
    if current_policy is Some(pol) && meta.policy != pol {
      raise InvalidRetryReport(
        "check policy changed since historical batch report; run a full batch inspection instead",
      )
    }
    if current_fail_on_empty is Some(expected_fail_on_empty) &&
      meta.fail_on_empty != expected_fail_on_empty {
      raise InvalidRetryReport(
        "fail_on_empty setting changed since historical batch report; run a full batch inspection instead",
      )
    }
  }

  if failed_files.is_empty() && failed_dirs.is_empty() {
    raise InvalidRetryReport(
      "historical batch report contains no failed files or failed directories to retry",
    )
  }

  {
    report_version,
    is_legacy,
    source_mode,
    failed_files,
    failed_dirs,
    filter: saved_filter,
    warnings,
  }
}

///|
/// Extract failed file paths from a previously serialized batch JSON report.
/// Rejects cancelled, incomplete, corrupted, duplicate, or escaping-path reports.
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
  // If summary exists, verify it is neither cancelled nor count-corrupted.
  if root.get("summary") is Some(Object(summary_obj)) {
    if summary_obj.get("cancelled") is Some(True) {
      raise InvalidContract(
        "cannot extract retry paths from a cancelled batch report",
      )
    }
    if summary_obj.get("finished") is Some(False) {
      raise InvalidContract(
        "cannot extract retry paths from an unfinished batch report",
      )
    }
    let has_scan_errors = match root.get("scan_errors") {
      Some(Array(list)) => !list.is_empty()
      _ => false
    }
    if summary_obj.get("complete") is Some(False) && !has_scan_errors {
      raise InvalidContract(
        "cannot extract retry paths from an incomplete batch report",
      )
    }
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
    let safe_path = validate_report_relative_path(path) catch {
      InvalidRetryReport(msg) => raise InvalidContract(msg)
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
    if seen.contains(safe_path) {
      raise InvalidContract(
        "duplicate file path in batch report results: \{Json(safe_path).stringify()}",
      )
    }
    seen[safe_path] = true
    if failed {
      paths.push(safe_path)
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
  let failed = previous.failed_paths()
  let pass_all : BatchFilter = {
    extensions: [],
    include_names: [],
    exclude_names: [],
    include_paths: [],
    exclude_paths: [],
  }
  self.run_batch_internal(
    failed,
    loader,
    policy,
    true,
    pass_all,
    previous.scan_errors,
    { fail_on_empty: policy.strict, mode: "retry", },
    on_progress,
    cancel,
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
  self.run_batch_internal(
    failed,
    loader,
    CheckPolicy::default(),
    false,
    pass_all,
    previous.scan_errors,
    { fail_on_empty: false, mode: "retry", },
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
  let scan_errors = normalize_scan_errors(raw_scan_errors)
  let selected : Array[String] = []
  let mut any_matching_ext = false
  for path in paths {
    let norm = normalize_batch_path(path)
    let segs = split_path_segments(norm)
    if !segs.is_empty() &&
      has_matching_extension(segs[segs.length() - 1], filter.extensions) {
      any_matching_ext = true
    }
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
    buf.write_string("\{scope_tag} FAILED (no files selected: \{why})\n")
  } else if self.all_compatible() {
    if s.total_selected == 0 {
      let why = match s.empty_reason {
        Some(r) => r
        None => "empty"
      }
      buf.write_string("\{scope_tag} COMPLETED (0 files selected: \{why})\n")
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
      buf.write_string("\n  - \{err.path} [\{err.kind}]: \{err.error}")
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
