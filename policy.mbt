///|
/// Options controlling contract JSON strictness when parsing.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContractParseOptions {
  reject_unknown_fields : Bool
  reject_suspicious_names : Bool
}

///|
pub extend ContractParseOptions with Eq::{equal, not_equal}

///|
pub extend ContractParseOptions with @debug.Debug::{to_repr}

///|
pub extend ContractParseOptions with ToJson::{to_json}

///|
pub extend ContractParseOptions with @json.FromJson::{from_json}

///|
pub fn ContractParseOptions::default() -> ContractParseOptions {
  { reject_unknown_fields: false, reject_suspicious_names: false, }
}

///|
pub fn ContractParseOptions::strict() -> ContractParseOptions {
  { reject_unknown_fields: true, reject_suspicious_names: true, }
}

///|
/// Structured diagnostic emitted when auditing a contract JSON document.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContractDiagnostic {
  code : String
  pointer : String
  message : String
  suggestion : String?
  blocking_in_strict : Bool
}

///|
pub extend ContractDiagnostic with Eq::{equal, not_equal}

///|
pub extend ContractDiagnostic with @debug.Debug::{to_repr}

///|
pub extend ContractDiagnostic with ToJson::{to_json}

///|
pub extend ContractDiagnostic with @json.FromJson::{from_json}

///|
/// Validation policy shared identically across SDK and CLI checks.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct CheckPolicy {
  strict : Bool
  allow_zero_matches : Bool
  min_matched_columns : Int32?
  min_match_ratio : Double?
  detect_delimiter_mismatch : Bool
  detect_suspicious_names : Bool
}

///|
pub extend CheckPolicy with Eq::{equal, not_equal}

///|
pub extend CheckPolicy with @debug.Debug::{to_repr}

///|
pub extend CheckPolicy with ToJson::{to_json}

///|
pub extend CheckPolicy with @json.FromJson::{from_json}

///|
/// Default backward-compatible lenient policy for header checking.
pub fn CheckPolicy::default() -> CheckPolicy {
  {
    strict: false,
    allow_zero_matches: true,
    min_matched_columns: None,
    min_match_ratio: None,
    detect_delimiter_mismatch: false,
    detect_suspicious_names: false,
  }
}

///|
/// Safe default policy for CSV normalization: blocks zero canonical column
/// matches so unrelated CSV data is never silently dropped.
pub fn CheckPolicy::normalize_default() -> CheckPolicy {
  {
    strict: false,
    allow_zero_matches: false,
    min_matched_columns: None,
    min_match_ratio: None,
    detect_delimiter_mismatch: false,
    detect_suspicious_names: false,
  }
}

///|
/// Recommended strict policy that prevents silent false-passes on loose contracts,
/// delimiter mismatches, invisible characters, and edge-whitespace header drift.
pub fn CheckPolicy::strict() -> CheckPolicy {
  {
    strict: true,
    allow_zero_matches: false,
    min_matched_columns: None,
    min_match_ratio: None,
    detect_delimiter_mismatch: true,
    detect_suspicious_names: true,
  }
}

///|
pub suberror PolicyError {
  InvalidPolicy(String)
}

///|
pub fn PolicyError::description(self : PolicyError) -> String {
  match self {
    InvalidPolicy(msg) => msg
  }
}

///|
/// Validate policy thresholds before running header checks.
pub fn CheckPolicy::validate(self : CheckPolicy) -> Unit raise PolicyError {
  if self.min_matched_columns is Some(min_cols) && min_cols < 0 {
    raise InvalidPolicy("min_matched_columns must be >= 0, got \{min_cols}")
  }
  if self.min_match_ratio is Some(ratio) {
    if ratio.is_nan() || ratio < 0.0 || ratio > 1.0 {
      raise InvalidPolicy(
        "min_match_ratio must be between 0.0 and 1.0, got \{ratio}",
      )
    }
  }
}

///|
fn is_invisible_or_control(ch : Char) -> Bool {
  let code = ch.to_int()
  // C0 controls (except handled elsewhere), DEL, C1 controls
  if (code >= 0x00 && code <= 0x1f) || (code >= 0x7f && code <= 0x9f) {
    return true
  }
  // Zero-width, BOM, word joiner, soft hyphen, line/paragraph separators, bidi controls
  code == 0x00ad ||
  code == 0x200b ||
  code == 0x200c ||
  code == 0x200d ||
  code == 0x200e ||
  code == 0x200f ||
  code == 0x2028 ||
  code == 0x2029 ||
  (code >= 0x202a && code <= 0x202e) ||
  code == 0x2060 ||
  (code >= 0x2066 && code <= 0x2069) ||
  code == 0xfeff
}

///|
fn has_invisible_char(name : String) -> Bool {
  for ch in name {
    if is_invisible_or_control(ch) {
      return true
    }
  }
  false
}

///|
fn trim_unicode_whitespace(name : String) -> String {
  let chars = name.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && chars[start].is_whitespace() {
    start += 1
  }
  while end > start && chars[end - 1].is_whitespace() {
    end -= 1
  }
  let buf = StringBuilder()
  for i = start; i < end; i = i + 1 {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn has_edge_whitespace(name : String) -> Bool {
  let chars = name.to_array()
  if chars.is_empty() {
    return false
  }
  chars[0].is_whitespace() || chars[chars.length() - 1].is_whitespace()
}

///|
fn closest_known_key(key : String, known : Array[String]) -> (String, Int32)? {
  let norm_key = normalize_identifier(key)
  let raw_chars = key.to_array()
  let norm_chars = norm_key.to_array()
  let mut best_name = ""
  let mut best_dist = 999
  for candidate in known {
    let norm_cand = normalize_identifier(candidate)
    if norm_key == norm_cand && !norm_key.is_empty() {
      return Some((candidate, 0))
    }
    let d1 = bounded_distance(raw_chars, candidate.to_array(), 2)
    let d2 = bounded_distance(norm_chars, norm_cand.to_array(), 2)
    let d = if d1 < d2 { d1 } else { d2 }
    if d < best_dist {
      best_dist = d
      best_name = candidate
    }
  }
  if best_dist <= 2 {
    Some((best_name, best_dist))
  } else {
    None
  }
}

///|
let root_known_keys : Array[String] = [
  "version", "delimiter", "columns", "allow_extra", "enforce_order",
]

///|
let column_known_keys : Array[String] = ["name", "aliases", "required"]

///|
/// Inspect parsed JSON object tree for unknown keys and likely configuration typos.
fn inspect_contract_json_keys(
  json : Json,
  diagnostics : Array[ContractDiagnostic],
) -> Unit {
  guard json is Object(root) else { return }
  let root_keys : Array[String] = []
  for k, _ in root {
    root_keys.push(k)
  }
  root_keys.sort()
  for k in root_keys {
    if !root_known_keys.contains(k) {
      let suggestion = match closest_known_key(k, root_known_keys) {
        Some((cand, _)) => Some(cand)
        None => None
      }
      let msg = match suggestion {
        Some(cand) =>
          "unknown contract field \{Json(k).stringify()}; did you mean \{Json(cand).stringify()}?"
        None => "unknown contract field \{Json(k).stringify()}"
      }
      diagnostics.push({
        code: if suggestion is Some(_) {
          "contract_field_typo"
        } else {
          "unknown_contract_field"
        },
        pointer: "/\{k}",
        message: msg,
        suggestion,
        blocking_in_strict: true,
      })
    }
  }
  if root.get("columns") is Some(Array(cols)) {
    for idx, item in cols {
      guard item is Object(col_obj) else { continue }
      let col_keys : Array[String] = []
      for k, _ in col_obj {
        col_keys.push(k)
      }
      col_keys.sort()
      for k in col_keys {
        if !column_known_keys.contains(k) {
          let suggestion = match closest_known_key(k, column_known_keys) {
            Some((cand, _)) => Some(cand)
            None => None
          }
          let msg = match suggestion {
            Some(cand) =>
              "unknown column field \{Json(k).stringify()}; did you mean \{Json(cand).stringify()}?"
            None => "unknown column field \{Json(k).stringify()}"
          }
          diagnostics.push({
            code: if suggestion is Some(_) {
              "contract_field_typo"
            } else {
              "unknown_contract_field"
            },
            pointer: "/columns/\{idx}/\{k}",
            message: msg,
            suggestion,
            blocking_in_strict: true,
          })
        }
      }
    }
  }
}

///|
/// Inspect contract column names/aliases for invisible characters, edge whitespace,
/// and loose all-optional + allow_extra risk.
fn inspect_contract_semantics(
  contract : Contract,
  diagnostics : Array[ContractDiagnostic],
) -> Unit {
  let mut any_required = false
  for idx, col in contract.columns {
    if col.required {
      any_required = true
    }
    if has_invisible_char(col.name) {
      diagnostics.push({
        code: "invisible_char_in_contract",
        pointer: "/columns/\{idx}/name",
        message: "column name \{Json(col.name).stringify()} contains invisible or control characters",
        suggestion: None,
        blocking_in_strict: true,
      })
    } else if has_edge_whitespace(col.name) {
      diagnostics.push({
        code: "edge_whitespace_in_contract",
        pointer: "/columns/\{idx}/name",
        message: "column name \{Json(col.name).stringify()} has leading or trailing whitespace",
        suggestion: Some(trim_unicode_whitespace(col.name)),
        blocking_in_strict: true,
      })
    }
    for aidx, alias_name in col.aliases {
      if has_invisible_char(alias_name) {
        diagnostics.push({
          code: "invisible_char_in_contract",
          pointer: "/columns/\{idx}/aliases/\{aidx}",
          message: "alias \{Json(alias_name).stringify()} contains invisible or control characters",
          suggestion: None,
          blocking_in_strict: true,
        })
      } else if has_edge_whitespace(alias_name) {
        diagnostics.push({
          code: "edge_whitespace_in_contract",
          pointer: "/columns/\{idx}/aliases/\{aidx}",
          message: "alias \{Json(alias_name).stringify()} has leading or trailing whitespace",
          suggestion: Some(trim_unicode_whitespace(alias_name)),
          blocking_in_strict: true,
        })
      }
    }
  }
  if !any_required && contract.allow_extra {
    diagnostics.push({
      code: "loose_contract_zero_match_risk",
      pointer: "/",
      message: "all columns are optional and allow_extra is true; unrelated CSV files may pass unless strict mode or min_matched_columns is enabled",
      suggestion: Some("enable --strict or set min_matched_columns >= 1"),
      blocking_in_strict: false,
    })
  }
}

///|
/// Parse and audit a contract JSON document, returning all non-fatal and strict
/// diagnostics (unknown fields, typos, invisible chars, edge whitespace, loose risk).
pub fn audit_contract_json(input : String) -> Array[ContractDiagnostic] raise {
  let json = decode_contract_document(input)
  let diagnostics : Array[ContractDiagnostic] = []
  inspect_contract_json_keys(json, diagnostics)
  let contract : Contract = @json.from_json(json)
  ignore(contract.prepare())
  inspect_contract_semantics(contract, diagnostics)
  diagnostics
}

///|
fn detect_alt_delimiter_mismatch(
  prepared : PreparedContract,
  header : Array[String],
  matched_count : Int32,
) -> (String, Array[Int32])? {
  let current = prepared.delimiter
  let candidates : Array[Delimiter] = match current {
    Comma => [Semicolon, Tab]
    Semicolon => [Comma, Tab]
    Tab => [Comma, Semicolon]
  }
  for alt in candidates {
    let alt_char = alt.character()
    let suspect_indices : Array[Int32] = []
    let mut alt_hits = 0
    for idx, field in header {
      if prepared.owners.contains(field) {
        continue
      }
      if !field.contains_char(alt_char) {
        continue
      }
      let split : Result[Array[String], HeaderError] = Ok(
        parse_header(field, alt),
      ) catch {
        e => Err(e)
      }
      if split is Ok(parts) && parts.length() >= 2 {
        let mut local_hits = 0
        for p in parts {
          if prepared.owners.contains(p) {
            local_hits += 1
          }
        }
        if local_hits > 0 {
          alt_hits += local_hits
          suspect_indices.push(idx)
        }
      }
    }
    if alt_hits > 0 && (matched_count == 0 || alt_hits > matched_count) {
      return Some((delimiter_name(alt), suspect_indices))
    }
  }
  None
}

///|
/// Apply additional strictness and anti-false-pass policy checks on top of a
/// base header report without duplicating core mapping logic.
fn apply_policy_checks(
  prepared : PreparedContract,
  header : Array[String],
  base : Report,
  policy : CheckPolicy,
) -> Report raise PolicyError {
  policy.validate()
  let issues : Array[Issue] = []
  for issue in base.issues {
    issues.push(issue)
  }
  let matched = base.mapping.length()
  let total_declared = prepared.contract.columns.length()
  let base_has_blocking = base.issues.any(fn(i) { i.blocking })

  // 1. Zero-match protection on non-empty headers.
  if !header.is_empty() && matched == 0 {
    if !policy.allow_zero_matches {
      issues.push({
        code: "zero_matched_columns",
        name: "",
        indices: [],
        blocking: true,
      })
    } else if !base_has_blocking {
      // Even under lenient configuration, emit an explicit non-blocking diagnostic
      // so all-optional + allow_extra zero-match cases are never completely silent.
      issues.push({
        code: "zero_matched_columns",
        name: "",
        indices: [],
        blocking: false,
      })
    }
  }

  // 2. Minimum matched column count threshold.
  if policy.min_matched_columns is Some(min_cols) && matched < min_cols {
    issues.push({
      code: "min_matched_columns",
      name: "\{matched}/\{min_cols}",
      indices: [],
      blocking: true,
    })
  }

  // 3. Minimum matched column ratio threshold.
  if policy.min_match_ratio is Some(min_ratio) && total_declared > 0 {
    let ratio = matched.to_double() / total_declared.to_double()
    if ratio < min_ratio {
      issues.push({
        code: "min_match_ratio",
        name: "\{matched}/\{total_declared} (< \{min_ratio})",
        indices: [],
        blocking: true,
      })
    }
  }

  // 4. Suspected delimiter mismatch detection.
  if policy.detect_delimiter_mismatch || policy.strict {
    if detect_alt_delimiter_mismatch(prepared, header, matched)
      is Some((suspected_delim, indices)) {
      issues.push({
        code: "suspected_delimiter_mismatch",
        name: suspected_delim,
        indices,
        blocking: true,
      })
    }
  }

  // 5. Suspicious names: invisible/control chars and edge whitespace on unmatched headers.
  if policy.detect_suspicious_names || policy.strict {
    for idx, field in header {
      if prepared.owners.contains(field) || is_blank_name(field) {
        continue
      }
      if field.contains("\u{0000}") {
        // Already reported as nul_header.
        continue
      }
      if has_invisible_char(field) {
        issues.push({
          code: "invisible_char_header",
          name: field,
          indices: [idx],
          blocking: true,
        })
      } else if has_edge_whitespace(field) {
        let trimmed = trim_unicode_whitespace(field)
        if prepared.owners.contains(trimmed) || policy.strict {
          issues.push({
            code: "edge_whitespace_header",
            name: field,
            indices: [idx],
            blocking: true,
          })
        }
      }
    }
  }

  {
    compatible: !issues.any(fn(i) { i.blocking }),
    mapping: base.mapping,
    issues,
  }
}

///|
/// Parse a JSON match threshold without allowing out-of-range values to
/// round to one or a non-zero threshold to underflow to zero.
pub fn CheckPolicy::parse_match_ratio(raw : String) -> Double raise PolicyError {
  let reason = "expected number between 0 and 1"
  let parsed = @json.parse(raw, preserve_number_repr=true) catch {
    _ => raise InvalidPolicy(reason)
  }
  guard parsed is Number(value, repr=Some(number)) else {
    raise InvalidPolicy(reason)
  }
  if compare_json_uint(number, 0) == 0 {
    return 0.0
  }
  let upper = compare_json_uint(number, 1)
  if upper == 0 {
    return 1.0
  }
  if upper > 0 || number.has_prefix("-") || !(value > 0.0 && value <= 1.0) {
    raise InvalidPolicy(reason)
  }
  value
}

///|
// Render untrusted fields separately so layout newlines remain intact.
// JSON and the original report continue to contain the exact input.
fn report_line(text : String) -> String {
  fn escape(ch : Char) -> Bool {
    let c = ch.to_int()
    c < 0x20 ||
    (c >= 0x7f && c <= 0x9f) ||
    c == 0x061c ||
    c == 0x200e ||
    c == 0x200f ||
    (c >= 0x2028 && c <= 0x202e) ||
    (c >= 0x2066 && c <= 0x2069)
  }
  if !text.any(escape) {
    return text
  }
  let buf = StringBuilder()
  for ch in text {
    match ch {
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ if escape(ch) => {
        buf.write_string("\\u")
        buf.write_string(ch.to_int().to_string(radix=16).pad_start(4, '0'))
      }
      _ => buf.write_char(ch)
    }
  }
  buf.to_string()
}
