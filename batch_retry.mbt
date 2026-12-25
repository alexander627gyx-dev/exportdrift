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
  // A leading ./ can conceal a drive prefix until normalization.
  let normalized = normalize_batch_path(raw)
  let chars = normalized.to_array()
  if chars.length() >= 2 && chars[1] == ':' {
    let drive = ascii_lower(chars[0])
    if drive >= 'a' && drive <= 'z' {
      raise InvalidRetryReport(
        "report path must be relative (rejected drive-qualified path \{Json(raw).stringify()})",
      )
    }
  }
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
  if val is Number(_, repr=Some(raw)) && compare_json_uint(raw, n) != 0 {
    raise InvalidRetryReport("\{context}.\{name} must be an exact integer")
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
  let (plan, _) = parse_retry_report_with_options(
    report_json,
    current_contract,
    current_policy~,
    current_fail_on_empty~,
    strict_binding~,
  )
  plan
}

///|
/// Validate once and recover the execution options for a retry. A v2
/// report retains its empty-selection guard even after a directory recovers.
pub fn parse_retry_report_with_options(
  report_json : String,
  current_contract : PreparedContract,
  current_policy~ : CheckPolicy? = None,
  current_fail_on_empty~ : Bool? = None,
  strict_binding~ : Bool = false,
) -> (RetryPlan, BatchOptions) raise RetryReportError {
  let content = if report_json.has_prefix("\u{feff}") {
    report_json[1:]
  } else {
    report_json[:]
  }
  let parsed = @json.parse(
    content,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    err => raise InvalidRetryReport("malformed JSON report: \{err.to_string()}")
  }
  guard parsed is Object(root) else {
    raise InvalidRetryReport("batch report root must be a JSON object")
  }

  let (report_version, failed_files, failed_dirs) = validated_report_paths(root)
  let is_legacy = report_version == 1
  let warnings : Array[String] = []
  let mut source_mode = "full"
  let mut saved_filter : BatchFilter? = None
  let mut fail_on_empty = false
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
    // Preserve the original spelling until thresholds have passed the same
    // checks as CLI input. Floating-point decoding can hide underflow or
    // round a fractional count to an integer.
    if meta_json is { "policy": Object(policy), .. } {
      if policy.get("min_matched_columns") is Some(Number(_, ..)) {
        ignore(json_int_field(policy, "min_matched_columns", "metadata.policy"))
      }
      if policy.get("min_match_ratio") is Some(Number(_, repr=Some(raw))) {
        ignore(CheckPolicy::parse_match_ratio(raw)) catch {
          InvalidPolicy(reason) =>
            raise InvalidRetryReport("invalid saved min_match_ratio: \{reason}")
        }
      }
    }
    let meta : BatchMetadata = @json.from_json(meta_json) catch {
      err =>
        raise InvalidRetryReport(
          "invalid batch report metadata: \{err.to_string()}",
        )
    }
    meta.policy.validate() catch {
      InvalidPolicy(reason) =>
        raise InvalidRetryReport("invalid saved policy: \{reason}")
    }
    fail_on_empty = meta.fail_on_empty || meta.policy.strict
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

  // Directory failures are intentionally outside the file filter. Files
  // retried directly must have been selectable in the original batch.
  if saved_filter is Some(filter) {
    let matcher = filter.compile()
    for path in failed_files {
      if !(matcher.select_path(path) is Selected) {
        raise InvalidRetryReport(
          "failed file outside the stored filter: \{Json(path).stringify()}",
        )
      }
    }
  }
  if failed_files.is_empty() && failed_dirs.is_empty() {
    raise InvalidRetryReport(
      "historical batch report contains no failed files or failed directories to retry",
    )
  }

  let plan : RetryPlan = {
    report_version,
    is_legacy,
    source_mode,
    failed_files,
    failed_dirs,
    filter: saved_filter,
    warnings,
  }
  (plan, { mode: "retry", fail_on_empty, })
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
  let parsed = @json.parse(
    content,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  guard parsed is Object(root) else {
    raise InvalidContract("batch report root must be a JSON object")
  }
  try {
    // Unversioned results-only documents predate batch summaries.
    if !root.contains("summary") &&
      !root.contains("report_version") &&
      !root.contains("metadata") &&
      !root.contains("scan_errors") {
      guard root.get("results") is Some(Array(entries)) else {
        raise InvalidRetryReport("batch report is missing a results array")
      }
      collect_failed_files(entries, None)
    } else {
      let (_, files, _) = validated_report_paths(root)
      files
    }
  } catch {
    InvalidRetryReport(msg) => raise InvalidContract(msg)
  }
}

///|
fn validated_report_paths(
  root : Map[String, Json],
) -> (Int32, Array[String], Array[String]) raise RetryReportError {
  let (report_version, is_legacy) = match root.get("report_version") {
    None => (1, true)
    Some(_) => {
      let ver = json_int_field(root, "report_version", "report")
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

  if is_legacy && root.contains("metadata") {
    raise InvalidRetryReport(
      "a batch report with v2 metadata requires report_version 2",
    )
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

  if summary_obj.contains("empty_failed") &&
    json_bool_field(summary_obj, "empty_failed", "summary") {
    raise InvalidRetryReport(
      "empty selection failure requires a full batch inspection",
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
  if complete && !scan_complete {
    raise InvalidRetryReport(
      "contradictory summary: complete=true despite directory scan failures",
    )
  }
  if !complete && failed_dirs.is_empty() {
    raise InvalidRetryReport(
      "historical batch report is marked incomplete with no recorded directory scan failures; run a full batch inspection instead",
    )
  }

  let files = collect_failed_files(entries, Some(summary_obj))
  (report_version, files, failed_dirs)
}

///|
fn collect_failed_files(
  entries : Array[Json],
  summary : Map[String, Json]?,
) -> Array[String] raise RetryReportError {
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
  if summary is Some(summary_obj) {
    let sum_compatible = json_int_field(summary_obj, "compatible", "summary")
    let sum_incompatible = json_int_field(
      summary_obj, "incompatible", "summary",
    )
    let sum_parse_errors = json_int_field(
      summary_obj, "parse_errors", "summary",
    )
    let sum_read_errors = json_int_field(summary_obj, "read_errors", "summary")
    if obs_compatible != sum_compatible ||
      obs_incompatible != sum_incompatible ||
      obs_parse != sum_parse_errors ||
      obs_read != sum_read_errors {
      raise InvalidRetryReport(
        "corrupted batch report: summary status counts do not match actual results array",
      )
    }
  }
  failed_files
}
