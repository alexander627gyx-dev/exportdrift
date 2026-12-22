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
