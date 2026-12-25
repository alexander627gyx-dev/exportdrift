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
  let text = replaced.to_string()
  let mut start = 0
  while text[start:].has_prefix("./") {
    start += 2
  }
  if text[start:].has_prefix("/") {
    start += 1
  }
  if start == 0 {
    text
  } else {
    text[start:].to_owned()
  }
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
fn match_segment_glob(pattern : SegmentGlob, text : String) -> Bool {
  match pattern {
    Literal(name) => name == text
    Recursive => true
    Wildcard(chars) =>
      match_glob(chars, text.iter(), c => c == '*', (c, ch) => {
        c == '?' || c == ch
      })
  }
}

///|
fn match_path_glob(pattern : Array[SegmentGlob], path : Array[String]) -> Bool {
  match_glob(
    pattern,
    path.iter(),
    token => token is Recursive,
    match_segment_glob,
  )
}

///|
/// Check whether a candidate relative path satisfies all filter criteria.
pub fn BatchFilter::matches_path(self : BatchFilter, path : String) -> Bool {
  self.compile().select_path(path) is Selected
}

///|
fn BatchFilter::snapshot(self : BatchFilter) -> BatchFilter {
  {
    extensions: self.extensions.copy(),
    include_names: self.include_names.copy(),
    exclude_names: self.exclude_names.copy(),
    include_paths: self.include_paths.copy(),
    exclude_paths: self.exclude_paths.copy(),
  }
}

///|
priv enum SegmentGlob {
  Literal(String)
  Wildcard(Array[Char])
  Recursive
}

///|
fn compile_segment(pattern : String) -> SegmentGlob {
  if pattern == "**" {
    Recursive
  } else if pattern.contains("*") || pattern.contains("?") {
    Wildcard(pattern.to_array())
  } else {
    Literal(pattern)
  }
}

///|
// A single DP row suffices for both character (*) and directory (**) globs.
// A star either matches zero items (left) or absorbs one more (above).
fn[T, U] match_glob(
  pattern : Array[T],
  input : Iter[U],
  star : (T) -> Bool,
  matches : (T, U) -> Bool,
) -> Bool {
  let row = FixedArray::make(pattern.length() + 1, false)
  row[0] = true
  for j, token in pattern {
    row[j + 1] = row[j] && star(token)
  }
  for item in input {
    let mut diagonal = row[0]
    row[0] = false
    for j, token in pattern {
      let above = row[j + 1]
      row[j + 1] = if star(token) {
        row[j] || above
      } else {
        diagonal && matches(token, item)
      }
      diagonal = above
    }
  }
  row[pattern.length()]
}

///|
priv struct BatchMatcher {
  extensions : Array[String]
  include_names : Array[SegmentGlob]
  exclude_names : Array[SegmentGlob]
  include_paths : Array[Array[SegmentGlob]]
  exclude_paths : Array[Array[SegmentGlob]]
}

///|
fn BatchFilter::compile(self : BatchFilter) -> BatchMatcher {
  let compile_path = (pat : String) => {
    split_path_segments(pat).map(compile_segment)
  }
  {
    extensions: self.extensions.map(ext => {
      to_ascii_lowercase(
        if ext.is_empty() || ext.has_prefix(".") {
          ext
        } else {
          "." + ext
        },
      )
    }),
    include_names: self.include_names.map(compile_segment),
    exclude_names: self.exclude_names.map(compile_segment),
    include_paths: self.include_paths.map(compile_path),
    exclude_paths: self.exclude_paths.map(compile_path),
  }
}

///|
priv enum Selection {
  ExtensionMismatch
  FilteredOut
  Selected
}

///|
fn BatchMatcher::select_path(self : BatchMatcher, path : String) -> Selection {
  let segs = split_path_segments(path)
  guard segs.last() is Some(name) else { return ExtensionMismatch }
  if !self.extensions.is_empty() {
    let lower = to_ascii_lowercase(name)
    if !self.extensions.any(ext => !ext.is_empty() && lower.has_suffix(ext)) {
      return ExtensionMismatch
    }
  }
  if (
      !self.include_names.is_empty() &&
      !self.include_names.any(pat => match_segment_glob(pat, name))
    ) ||
    self.exclude_names.any(pat => match_segment_glob(pat, name)) ||
    (
      !self.include_paths.is_empty() &&
      !self.include_paths.any(pat => match_path_glob(pat, segs))
    ) ||
    self.exclude_paths.any(pat => match_path_glob(pat, segs)) {
    FilteredOut
  } else {
    Selected
  }
}
