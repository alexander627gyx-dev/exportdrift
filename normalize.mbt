///|
/// Strategy for handling input CSV columns not declared in the contract.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ExtraColumnsPolicy {
  Keep
  Drop
  Reject
}

///|
pub extend ExtraColumnsPolicy with Eq::{equal, not_equal}

///|
pub extend ExtraColumnsPolicy with @debug.Debug::{to_repr}

///|
pub extend ExtraColumnsPolicy with ToJson::{to_json}

///|
pub extend ExtraColumnsPolicy with @json.FromJson::{from_json}

///|
/// Output record terminator style for normalized CSV files.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum LineEnding {
  Lf
  Crlf
}

///|
pub extend LineEnding with Eq::{equal, not_equal}

///|
pub extend LineEnding with @debug.Debug::{to_repr}

///|
pub extend LineEnding with ToJson::{to_json}

///|
pub extend LineEnding with @json.FromJson::{from_json}

///|
fn LineEnding::as_str(self : LineEnding) -> String {
  match self {
    Lf => "\n"
    Crlf => "\r\n"
  }
}

///|
/// Options controlling CSV normalization and canonical column rewriting.
#derive(Eq, Debug)
pub(all) struct NormalizeOptions {
  extra_columns : ExtraColumnsPolicy
  output_delimiter : Delimiter?
  defaults : Map[String, String]
  line_ending : LineEnding
  write_bom : Bool
}

///|
pub extend NormalizeOptions with Eq::{equal, not_equal}

///|
pub extend NormalizeOptions with @debug.Debug::{to_repr}

///|
pub fn NormalizeOptions::default() -> NormalizeOptions {
  {
    extra_columns: Drop,
    output_delimiter: None,
    defaults: Map([]),
    line_ending: Lf,
    write_bom: false,
  }
}

///|
/// Summary statistics returned after streaming normalization finishes.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct NormalizeStats {
  input_columns : Int32
  output_columns : Int32
  data_rows : Int32
  mapped_columns : Int32
  defaulted_columns : Int32
  kept_extra_columns : Int32
  dropped_extra_columns : Int32
  output_delimiter : String
  output_headers : Array[String]
  warnings : Array[String]
}

///|
pub extend NormalizeStats with Eq::{equal, not_equal}

///|
pub extend NormalizeStats with @debug.Debug::{to_repr}

///|
pub extend NormalizeStats with ToJson::{to_json}

///|
pub extend NormalizeStats with @json.FromJson::{from_json}

///|
/// Structured errors raised during CSV parsing or normalization.
pub suberror NormalizeError {
  EmptyInput
  SyntaxError(Int32, Int32, Int32, String)
  RowWidthMismatch(Int32, Int32, Int32, Int32)
  IncompatibleHeader(Report)
  RejectedExtraColumns(Array[String])
  UnknownDefaultColumn(String)
  InvalidPolicyOption(String)
  Cancelled(Int32)
}

///|
pub fn NormalizeError::description(self : NormalizeError) -> String {
  match self {
    EmptyInput => "CSV input is empty"
    SyntaxError(record, line, column, detail) =>
      "CSV syntax error at record \{record} (line \{line}, column \{column}): \{detail}"
    RowWidthMismatch(record, line, expected, actual) =>
      "row width mismatch at record \{record} (line \{line}): expected \{expected} field(s) to match header, got \{actual}"
    IncompatibleHeader(report) => {
      let codes = report.issues
        .filter(fn(i) { i.blocking })
        .map(fn(i) { i.code })
      if codes[:] is ["zero_matched_columns"] {
        "incompatible CSV header: " +
        codes.join(", ") +
        " (no input columns matched declared contract fields; refusing to drop input data — pass --allow-zero-matches to override)"
      } else {
        "incompatible CSV header: " + codes.join(", ")
      }
    }
    RejectedExtraColumns(names) =>
      "extra columns rejected by policy: " +
      names.map(fn(n) { Json(n).stringify() }).join(", ")
    UnknownDefaultColumn(name) =>
      "default value specified for undeclared column \{Json(name).stringify()}"
    InvalidPolicyOption(msg) => "invalid check policy: \{msg}"
    Cancelled(rows) =>
      "normalization cancelled after \{rows} data row(s); output was not published"
  }
}

///|
fn delimiter_name(delimiter : Delimiter) -> String {
  match delimiter {
    Comma => "comma"
    Semicolon => "semicolon"
    Tab => "tab"
  }
}

///|
/// Format one CSV field according to RFC 4180 using the target delimiter.
pub fn format_csv_field(value : String, delimiter : Delimiter) -> String {
  let sep = delimiter.character()
  let mut needs_quote = false
  for ch in value {
    if ch == sep || ch == '"' || ch == '\r' || ch == '\n' {
      needs_quote = true
      break
    }
  }
  if !needs_quote {
    return value
  }
  let buf = StringBuilder()
  buf.write_char('"')
  for ch in value {
    if ch == '"' {
      buf.write_string("\"\"")
    } else {
      buf.write_char(ch)
    }
  }
  buf.write_char('"')
  buf.to_string()
}

///|
/// Format an entire CSV logical record without trailing newline.
pub fn format_csv_record(
  fields : Array[String],
  delimiter : Delimiter,
) -> String {
  let sep = delimiter.character()
  let buf = StringBuilder()
  for i = 0; i < fields.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(sep)
    }
    let value = fields[i]
    let encoded = encode_record_field(value, delimiter, fields.length())
    // A leading FEFF in the first name must survive a subsequent BOM-aware read.
    if i == 0 && value.has_prefix("\u{feff}") && encoded == value {
      buf.write_char('"')
      buf.write_string(value)
      buf.write_char('"')
    } else {
      buf.write_string(encoded)
    }
  }
  buf.to_string()
}

///|
/// Compute the UTF-8 encoded byte length of a single Unicode scalar value.
fn utf8_char_bytes(ch : Char) -> Int32 {
  let code = ch.to_int()
  if code < 0x80 {
    1
  } else if code < 0x800 {
    2
  } else if code < 0x10000 {
    3
  } else {
    4
  }
}

///|
/// Incremental RFC 4180 CSV record parser that retains only current-record state
/// across arbitrary text chunks (handling BOM, CRLF split across chunks, multiline
/// quoted fields, escaped quotes, empty fields, and exact line/column locations).
struct CsvStreamParser {
  mut closed : Bool
  separator : Char
  header_limit : Int32?
  record_limit : Int32?
  mut state : FieldState
  mut pending_cr : Bool
  mut quoted_cr : Bool
  mut saw_first_char : Bool
  mut current_record_bytes : Int32
  mut field_buf : StringBuilder
  mut fields : Array[String]
  mut has_record_data : Bool
  mut record_number : Int32
  mut record_start_line : Int32
  mut line : Int32
  mut col : Int32
}

///|
pub fn CsvStreamParser::new(
  delimiter : Delimiter,
  header_limit~ : Int32? = None,
  record_limit~ : Int32? = None,
) -> CsvStreamParser {
  {
    closed: false,
    separator: delimiter.character(),
    header_limit,
    record_limit,
    state: Start,
    pending_cr: false,
    quoted_cr: false,
    saw_first_char: false,
    current_record_bytes: 0,
    field_buf: StringBuilder(),
    fields: [],
    has_record_data: false,
    record_number: 1,
    record_start_line: 1,
    line: 1,
    col: 0,
  }
}

///|
fn CsvStreamParser::charge_bytes(
  self : CsvStreamParser,
  ch : Char,
) -> Unit raise NormalizeError {
  if self.header_limit is None && self.record_limit is None {
    return
  }
  self.current_record_bytes += utf8_char_bytes(ch)
  if self.record_number == 1 &&
    self.header_limit is Some(limit) &&
    self.current_record_bytes > limit {
    raise SyntaxError(
      1,
      self.line,
      self.col + 1,
      "CSV header exceeds \{limit} bytes",
    )
  }
  if self.record_limit is Some(limit) && self.current_record_bytes > limit {
    raise SyntaxError(
      self.record_number,
      self.line,
      self.col + 1,
      "CSV record exceeds \{limit} bytes",
    )
  }
}

///|
/// Feed a decoded text chunk into the incremental CSV parser.
/// Invokes `on_record(record_number, start_line, fields)` immediately as each
/// complete logical record ends. Set `eof=true` on the final chunk. EOF or
/// an error closes the parser. Do not call feed from inside the callback.
pub fn CsvStreamParser::feed(
  self : CsvStreamParser,
  chunk : String,
  eof~ : Bool = false,
  on_record : (Int32, Int32, Array[String]) -> Unit raise NormalizeError,
) -> Unit raise NormalizeError {
  self.begin_chunk()
  self.consume(chunk, eof, on_record)
  self.closed = eof
}

///|
fn CsvStreamParser::consume(
  self : CsvStreamParser,
  chunk : String,
  eof : Bool,
  on_record : (Int32, Int32, Array[String]) -> Unit raise NormalizeError,
) -> Unit raise NormalizeError {
  for ch in chunk {
    // Handle a trailing '\r' carried over from the previous character or chunk.
    if self.pending_cr {
      self.pending_cr = false
      if ch == '\n' {
        // Complete CRLF sequence; line counter was already incremented on '\r'.
        continue
      }
    }
    if !self.saw_first_char {
      self.saw_first_char = true
      if ch == '\u{feff}' {
        self.charge_bytes(ch)
        continue
      }
    }
    if ch == '\u{0000}' {
      raise SyntaxError(
        self.record_number,
        self.line,
        self.col + 1,
        "NUL byte in CSV record",
      )
    }

    if self.state is Quoted {
      self.charge_bytes(ch)
      if ch == '"' {
        self.quoted_cr = false
        self.col += 1
        self.state = AfterQuote
      } else if ch == '\r' {
        self.field_buf.write_char(ch)
        self.line += 1
        self.col = 0
        self.quoted_cr = true
      } else if ch == '\n' {
        self.field_buf.write_char(ch)
        if !self.quoted_cr {
          self.line += 1
        }
        self.quoted_cr = false
        self.col = 0
      } else {
        self.field_buf.write_char(ch)
        self.quoted_cr = false
        self.col += 1
      }
      continue
    }

    if ch == '\r' || ch == '\n' {
      if !self.has_record_data && self.fields.is_empty() {
        // An empty first line before any header is a syntax/empty-header error;
        // trailing blank lines after valid records are rejected on non-1-column schemas
        // by width mismatch unless strictly empty trailing newline at EOF.
        if self.record_number == 1 {
          raise SyntaxError(1, self.line, 1, "the CSV header is empty")
        }
        // Emit empty single-field record so width checks catch stray blank lines
        // deterministically when header has >1 columns.
        let rec_no = self.record_number
        let start_line = self.record_start_line
        self.record_number += 1
        self.line += 1
        self.col = 0
        self.current_record_bytes = 0
        self.record_start_line = self.line
        if ch == '\r' {
          self.pending_cr = true
        }
        on_record(rec_no, start_line, [""])
        continue
      }
      self.fields.push(self.field_buf.to_string())
      self.field_buf = StringBuilder()
      let finished = self.fields
      self.fields = []
      let rec_no = self.record_number
      let start_line = self.record_start_line
      self.has_record_data = false
      self.state = Start
      self.record_number += 1
      self.line += 1
      self.col = 0
      self.current_record_bytes = 0
      self.record_start_line = self.line
      if ch == '\r' {
        self.pending_cr = true
      }
      on_record(rec_no, start_line, finished)
      continue
    }

    self.charge_bytes(ch)
    self.col += 1
    if !self.has_record_data {
      self.has_record_data = true
      self.record_start_line = self.line
    }

    if ch == self.separator {
      self.fields.push(self.field_buf.to_string())
      self.field_buf = StringBuilder()
      self.state = Start
      continue
    }

    self.state = match self.state {
      Start if ch == '"' => Quoted
      Start | Unquoted => {
        if ch == '"' {
          raise SyntaxError(
            self.record_number,
            self.line,
            self.col,
            "unexpected quote inside unquoted field",
          )
        }
        self.field_buf.write_char(ch)
        Unquoted
      }
      AfterQuote if ch == '"' => {
        self.field_buf.write_char('"')
        Quoted
      }
      AfterQuote =>
        raise SyntaxError(
          self.record_number,
          self.line,
          self.col,
          "unexpected text after closing quote",
        )
      Quoted => Quoted
    }
  }

  if eof {
    if self.state is Quoted {
      raise SyntaxError(
        self.record_number,
        self.line,
        self.col + 1,
        "unclosed quoted field at EOF",
      )
    }
    if self.has_record_data || !self.fields.is_empty() {
      self.fields.push(self.field_buf.to_string())
      self.field_buf = StringBuilder()
      let finished = self.fields
      self.fields = []
      let rec_no = self.record_number
      let start_line = self.record_start_line
      self.has_record_data = false
      self.state = Start
      self.record_number += 1
      on_record(rec_no, start_line, finished)
    } else if self.record_number == 1 {
      raise EmptyInput
    }
  }
}

///|
priv enum ColumnPlanSource {
  FromInput(Int32)
  DefaultValue(String)
}

///|
/// Streaming CSV normalizer that rewrites headers to canonical names, reorders
/// columns per contract declaration, fills optional defaults, handles extra columns,
/// converts delimiters, checks per-row field counts, and flushes chunked output.
struct CsvNormalizer {
  prepared : PreparedContract
  options : NormalizeOptions
  policy : CheckPolicy
  out_delimiter : Delimiter
  parser : CsvStreamParser
  mut initialized : Bool
  mut closed : Bool
  mut input_columns : Int32
  mut plan : Array[ColumnPlanSource]
  mut output_headers : Array[String]
  mut mapped_columns : Int32
  mut defaulted_columns : Int32
  mut kept_extra_columns : Int32
  mut dropped_extra_columns : Int32
  mut data_rows : Int32
  mut buffered_chars : Int32
  mut warnings : Array[String]
  mut out_buf : StringBuilder
}

///|
pub fn CsvNormalizer::new(
  prepared : PreparedContract,
  options~ : NormalizeOptions = NormalizeOptions::default(),
  policy~ : CheckPolicy = CheckPolicy::normalize_default(),
  header_limit~ : Int32? = Some(65536),
  record_limit~ : Int32? = Some(16 * 1024 * 1024),
) -> CsvNormalizer raise NormalizeError {
  policy.validate() catch {
    InvalidPolicy(msg) => raise InvalidPolicyOption(msg)
  }
  if header_limit is Some(limit) && limit <= 0 {
    raise InvalidPolicyOption("header_limit must be positive")
  }
  if record_limit is Some(limit) && limit <= 0 {
    raise InvalidPolicyOption("record_limit must be positive")
  }
  // Validate that every configured default refers to a declared contract column.
  for key, value in options.defaults {
    if prepared.canonical_index(key) is None {
      raise UnknownDefaultColumn(key)
    }
    if value.contains("\u{0000}") {
      raise InvalidPolicyOption(
        "default for column \{Json(key).stringify()} contains NUL",
      )
    }
  }
  let out_delimiter = match options.output_delimiter {
    Some(d) => d
    None => prepared.separator()
  }
  {
    prepared,
    options: { ..options, defaults: options.defaults.copy(), },
    policy,
    out_delimiter,
    parser: CsvStreamParser::new(
      prepared.separator(),
      header_limit~,
      record_limit~,
    ),
    initialized: false,
    closed: false,
    input_columns: 0,
    plan: [],
    output_headers: [],
    mapped_columns: 0,
    defaulted_columns: 0,
    kept_extra_columns: 0,
    dropped_extra_columns: 0,
    data_rows: 0,
    buffered_chars: 0,
    warnings: [],
    out_buf: StringBuilder(),
  }
}

///|
fn CsvNormalizer::flush_if_needed(
  self : CsvNormalizer,
  force : Bool,
  on_output : (String) -> Unit,
  cancel : CancellationToken,
) -> Unit raise NormalizeError {
  if self.buffered_chars == 0 {
    return
  }
  if force || self.buffered_chars >= 65536 {
    let chunk = self.out_buf.to_string()
    self.out_buf = StringBuilder()
    self.buffered_chars = 0
    on_output(chunk)
    if cancel.is_cancelled() {
      raise Cancelled(self.data_rows)
    }
  }
}

///|
/// Feed an input text chunk and emit normalized CSV output chunks via `on_output`.
/// EOF, cancellation or failure closes the normalizer. On failure, discard
/// all previously emitted output and use a fresh instance to retry.
pub fn CsvNormalizer::feed(
  self : CsvNormalizer,
  chunk : String,
  eof~ : Bool = false,
  on_output : (String) -> Unit,
  cancel~ : CancellationToken = CancellationToken::new(),
) -> Unit raise NormalizeError {
  if self.closed {
    raise InvalidPolicyOption("normalizer is closed")
  }
  self.closed = true
  if cancel.is_cancelled() {
    raise Cancelled(self.data_rows)
  }
  let eol = self.options.line_ending.as_str()
  let out_delim = self.out_delimiter
  self.parser.feed(chunk, eof~, (record_no, start_line, fields) => {
    if cancel.is_cancelled() {
      raise Cancelled(self.data_rows)
    }
    if !self.initialized {
      let report = self.prepared.check_header_with_policy(fields, self.policy) catch {
        InvalidPolicy(msg) => raise InvalidPolicyOption(msg)
      }
      if !report.compatible {
        raise IncompatibleHeader(report)
      }
      self.input_columns = fields.length()

      // Index matched canonical columns -> input column index.
      let matched_by_name : Map[String, Int32] = Map([])
      let used_input = FixedArray::make(fields.length(), false)
      for binding in report.mapping {
        matched_by_name[binding.name] = binding.index
        used_input[binding.index] = true
      }

      let extras : Array[(Int32, String)] = []
      for i = 0; i < fields.length(); i = i + 1 {
        if !used_input[i] {
          extras.push((i, fields[i]))
        }
      }
      if self.options.extra_columns is Reject && !extras.is_empty() {
        raise RejectedExtraColumns(extras.map(fn(e) { e.1 }))
      }

      let plan : Array[ColumnPlanSource] = []
      let headers : Array[String] = []
      let mut mapped_count = 0
      let mut defaulted_count = 0
      for col in self.prepared.contract.columns {
        headers.push(col.name)
        match matched_by_name.get(col.name) {
          Some(idx) => {
            plan.push(FromInput(idx))
            mapped_count += 1
          }
          None => {
            let fallback = match self.options.defaults.get(col.name) {
              Some(v) => v
              None => ""
            }
            plan.push(DefaultValue(fallback))
            defaulted_count += 1
          }
        }
      }
      let mut kept_extras = 0
      let mut dropped_extras = 0
      match self.options.extra_columns {
        Keep =>
          for pair in extras {
            let (idx, name) = pair
            headers.push(name)
            plan.push(FromInput(idx))
            kept_extras += 1
          }
        Drop => dropped_extras = extras.length()
        Reject => ()
      }

      self.plan = plan
      self.output_headers = headers
      self.mapped_columns = mapped_count
      self.defaulted_columns = defaulted_count
      self.kept_extra_columns = kept_extras
      self.dropped_extra_columns = dropped_extras
      let warnings : Array[String] = []
      // Explicitly warn whenever zero-match normalization was opted into.
      if mapped_count == 0 {
        if kept_extras == 0 && dropped_extras > 0 {
          warnings.push(
            "zero canonical columns matched and all \{dropped_extras} input column(s) were dropped (allow_zero_matches=true); output contains only default/empty values",
          )
        } else {
          warnings.push(
            "zero canonical columns matched (allow_zero_matches=true); no input column mapped to contract fields (defaults filled for \{defaulted_count} column(s), kept \{kept_extras} extra column(s))",
          )
        }
      }
      self.warnings = warnings
      self.initialized = true

      if self.options.write_bom {
        self.out_buf.write_char('\u{feff}')
        self.buffered_chars += 1
      }
      let header_line = format_csv_record(headers, out_delim)
      self.out_buf.write_string(header_line)
      self.out_buf.write_string(eol)
      self.buffered_chars += header_line.length() + eol.length()
      return
    }

    if fields.length() != self.input_columns {
      raise RowWidthMismatch(
        record_no,
        start_line,
        self.input_columns,
        fields.length(),
      )
    }

    let sep = out_delim.character()
    for i = 0; i < self.plan.length(); i = i + 1 {
      if i > 0 {
        self.out_buf.write_char(sep)
        self.buffered_chars += 1
      }
      let value = match self.plan[i] {
        FromInput(idx) => fields[idx]
        DefaultValue(v) => v
      }
      let formatted = encode_record_field(value, out_delim, self.plan.length())
      self.out_buf.write_string(formatted)
      self.buffered_chars += formatted.length()
    }
    self.out_buf.write_string(eol)
    self.buffered_chars += eol.length()
    self.data_rows += 1
    if self.buffered_chars >= 65536 {
      self.flush_if_needed(false, on_output, cancel)
    }
  })
  self.flush_if_needed(eof, on_output, cancel)
  self.closed = eof
}

///|
/// Return summary statistics of the normalization run.
pub fn CsvNormalizer::stats(self : CsvNormalizer) -> NormalizeStats {
  {
    input_columns: self.input_columns,
    output_columns: self.output_headers.length(),
    data_rows: self.data_rows,
    mapped_columns: self.mapped_columns,
    defaulted_columns: self.defaulted_columns,
    kept_extra_columns: self.kept_extra_columns,
    dropped_extra_columns: self.dropped_extra_columns,
    output_delimiter: delimiter_name(self.out_delimiter),
    output_headers: self.output_headers.copy(),
    warnings: self.warnings.copy(),
  }
}

///|
/// Convenience helper to normalize a complete in-memory CSV string in one call.
/// Defaults to `CheckPolicy::normalize_default()` which blocks zero-match inputs
/// so unrelated data is never silently discarded.
pub fn PreparedContract::normalize_csv(
  self : PreparedContract,
  csv : String,
  options~ : NormalizeOptions = NormalizeOptions::default(),
  policy~ : CheckPolicy = CheckPolicy::normalize_default(),
) -> (String, NormalizeStats) raise NormalizeError {
  let normalizer = CsvNormalizer::new(self, options~, policy~)
  let out = StringBuilder()
  normalizer.feed(csv, eof=true, fn(part) { out.write_string(part) })
  (out.to_string(), normalizer.stats())
}

///|
// Readers that skip blank lines must still see a single empty field.
fn encode_record_field(
  value : String,
  delimiter : Delimiter,
  width : Int32,
) -> String {
  if width == 1 && value.is_empty() {
    "\"\""
  } else {
    format_csv_field(value, delimiter)
  }
}

///|
// Keep the parser locked while invoking record callbacks.
// Reopen only after a successful non-final chunk.
fn CsvStreamParser::begin_chunk(
  self : CsvStreamParser,
) -> Unit raise NormalizeError {
  if self.closed {
    raise SyntaxError(
      self.record_number,
      self.line,
      self.col + 1,
      "CSV stream is closed or already processing a chunk",
    )
  }
  self.closed = true
}
