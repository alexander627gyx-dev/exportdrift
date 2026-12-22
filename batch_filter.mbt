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
