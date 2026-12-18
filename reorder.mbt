///|
/// Record numbers start at one (the header). Values never appear in diagnostics.
pub suberror ReorderError {
  UnsafeHeader(Report)
  InvalidRecord(Int32, String)
}

///|
fn needs_quotes(value : String, separator : Char) -> Bool {
  value.any(c => c == separator || c is ('"' | '\r' | '\n'))
}

///|
fn write_record(
  output : StringBuilder,
  values : Array[String],
  indices : Array[Int32],
  separator : Char,
  optional_quotes : Bool,
) -> Unit {
  for i, index in indices {
    if i > 0 {
      output.write_char(separator)
    }
    let value = values[index]
    let protect_first = i == 0 &&
      optional_quotes &&
      (
        value.has_prefix("\u{feff}") ||
        (indices.length() == 1 && value.is_empty())
      )
    if protect_first || needs_quotes(value, separator) {
      output.write_char('"')
      output.write_string(value.replace_all(old="\"", new="\"\""))
      output.write_char('"')
    } else {
      output.write_string(value)
    }
  }
  output.write_string("\r\n")
}

///|
/// Incremental CSV transformation. Retains the current logical record and
/// the column permutation only. Make a new instance for each input file.
struct CsvReorderer {
  prepared : PreparedContract
  mut scanner : HeaderScanner
  pending : StringBuilder
  fields : Array[String]
  order : Array[Int32]
  mut number : Int32
  mut count : Int32
  mut bytes : Int32
  mut spare_quotes : Bool
  mut skip_lf : Bool
  mut closed : Bool
  header_limit : Int32?
  record_limit : Int32?
}

///|
/// Optional input byte limits exclude record terminators and include quoting.
pub fn PreparedContract::reorderer(
  self : PreparedContract,
  header_limit? : Int32,
  record_limit? : Int32,
) -> CsvReorderer {
  {
    prepared: self,
    scanner: HeaderScanner::new(self.delimiter),
    pending: StringBuilder(),
    fields: [],
    order: [],
    number: 1,
    count: 0,
    bytes: 0,
    spare_quotes: false,
    skip_lf: false,
    closed: false,
    header_limit,
    record_limit,
  }
}

///|
fn CsvReorderer::finish_field(self : CsvReorderer, last : StringView) -> Unit {
  self.count += 1
  if self.number > 1 && self.count > self.order.length() {
    self.pending.reset()
    return
  }
  let raw = if self.pending.is_empty() {
    last
  } else {
    self.pending.write_view(last)
    let joined = self.pending.to_string()
    self.pending.reset()
    joined[:]
  }
  let skip_bom = self.number == 1 &&
    self.count == 1 &&
    raw.has_prefix("\u{feff}")
  let value = decode_field(if skip_bom { raw[1:] } else { raw })
  // Minimal CSV encoding can reclaim a redundant quote pair anywhere
  // in the row. At most one optional pair is added to the first field.
  if self.number > 1 &&
    self.record_limit is Some(_) &&
    !self.spare_quotes &&
    raw.has_prefix("\"") &&
    !needs_quotes(value, self.scanner.separator) {
    self.spare_quotes = true
  }
  self.fields.push(value)
}

///|
fn CsvReorderer::finish_record(
  self : CsvReorderer,
  output : StringBuilder,
) -> Unit raise ReorderError {
  if self.number == 1 {
    let report = self.prepared.check_header_with_policy(
      self.fields,
      CheckPolicy::normalize_default(),
    ) catch {
      InvalidPolicy(reason) => raise InvalidRecord(1, reason)
    }
    if report.issues.any(i => i.blocking && i.code != "order_changed") {
      raise UnsafeHeader(report)
    }
    for binding in report.mapping {
      self.order.push(binding.index)
      self.fields[binding.index] = binding.name
    }
    for issue in report.issues {
      if issue.code == "extra_column" {
        self.order.push(issue.indices[0])
      }
    }
  } else if self.count != self.order.length() {
    raise InvalidRecord(
      self.number,
      "expected \{self.order.length()} fields, found \{self.count}",
    )
  }
  // A leading U+FEFF is data after the header. Don't expand a full
  // record beyond the byte limit and make the output unreadable on retry.
  let optional_quotes = match self.record_limit {
    Some(limit) if self.number > 1 =>
      self.spare_quotes || limit - self.bytes >= 2
    _ => true
  }
  write_record(
    output,
    self.fields,
    self.order,
    self.prepared.delimiter.character(),
    optional_quotes,
  )
  self.fields.clear()
  self.scanner = HeaderScanner::new(self.prepared.delimiter)
  self.number += 1
  self.count = 0
  self.bytes = 0
  self.spare_quotes = false
}

///|
fn CsvReorderer::account(
  self : CsvReorderer,
  part : StringView,
) -> Unit raise ReorderError {
  let limit = if self.number == 1 {
    self.header_limit
  } else {
    self.record_limit
  }
  guard limit is Some(maximum) else {
    self.bytes += part.length()
    return
  }
  for ch in part {
    let n = ch.to_int()
    self.bytes += if n < 128 {
      1
    } else if n < 2048 {
      2
    } else if n < 65536 {
      3
    } else {
      4
    }
    if self.bytes > maximum {
      raise InvalidRecord(self.number, "exceeds \{maximum} bytes")
    }
  }
}

///|
/// Supply decoded chunks in order, ending with eof=true (possibly with an
/// empty final chunk). Returns only complete records. Discard prior output
/// on failure. Both EOF and errors close the transformer.
pub fn CsvReorderer::feed(
  self : CsvReorderer,
  chunk : String,
  eof~ : Bool = false,
) -> String raise ReorderError {
  if self.closed {
    raise InvalidRecord(self.number, "normalizer is closed")
  }
  self.closed = true
  let out = StringBuilder()
  let mut rest = chunk[:]
  if self.skip_lf && !rest.is_empty() {
    if rest.has_prefix("\n") {
      rest = rest[1:]
    }
    self.skip_lf = false
  }
  while !rest.is_empty() || (eof && (self.number == 1 || self.bytes > 0)) {
    let mut start = 0
    let boundary = self.scanner.scan(
      rest,
      eof,
      end => {
        self.finish_field(rest[start:end])
        start = end + 1
      },
      body=self.number > 1,
    ) catch {
      error => {
        let message = match error {
          UnclosedQuote => "unclosed quote"
          NulInHeader(position) => "NUL at position \{position}"
          _ => error.description()
        }
        raise InvalidRecord(self.number, message)
      }
    }
    if boundary is None {
      self.account(rest)
      self.pending.write_view(rest[start:])
      break
    }
    // The final field ends at the record terminator or exactly at EOF.
    let end = start - 1
    self.account(rest[:end])
    self.finish_record(out)
    if end == rest.length() {
      break
    }
    let tail = rest[end:]
    self.skip_lf = tail == "\r"
    rest = if tail.has_prefix("\r\n") { tail[2:] } else { tail[1:] }
  }
  self.closed = eof
  out.to_string()
}

///|
/// Canonicalize names and order. Preserve extra columns at the end and
/// omit absent optional columns. Only order violations can be repaired.
pub fn PreparedContract::reorder_csv(
  self : PreparedContract,
  csv : String,
) -> String raise ReorderError {
  self.reorderer().feed(csv, eof=true)
}
