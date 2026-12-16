///|
#derive(Eq, Debug)
pub(all) enum Delimiter {
  Comma
  Semicolon
  Tab
}

///|
pub extend Delimiter with Eq::{equal, not_equal}

///|
pub extend Delimiter with @debug.Debug::{to_repr}

///|
pub fn Delimiter::character(self : Delimiter) -> Char {
  match self {
    Comma => ','
    Semicolon => ';'
    Tab => '\t'
  }
}

///|
/// Positions count Unicode scalars from one, excluding the optional leading BOM.
pub suberror HeaderError {
  EmptyHeader
  UnexpectedQuote(Int32)
  TextAfterQuote(Int32)
  UnclosedQuote
  IncompleteHeader
  NulInHeader(Int32)
}

///|
pub fn HeaderError::description(self : HeaderError) -> String {
  match self {
    EmptyHeader => "the CSV header is empty"
    UnexpectedQuote(position) => "unexpected quote at position \{position}"
    TextAfterQuote(position) =>
      "unexpected text after a closing quote at position \{position}"
    UnclosedQuote => "the CSV header has an unclosed quote"
    IncompleteHeader => "the available prefix ends before the CSV header"
    NulInHeader(position) => "NUL in the CSV header at position \{position}"
  }
}

///|
priv enum FieldState {
  Start
  Unquoted
  Quoted
  AfterQuote
}

///|
/// Incremental first-record length scan. Only parser state is retained.
struct HeaderScanner {
  separator : Char
  mut state : FieldState
  mut length : Int32
  mut bom : Int32
  mut completed : Int32?
}

///|
pub fn HeaderScanner::new(delimiter : Delimiter) -> HeaderScanner {
  {
    separator: delimiter.character(),
    state: Start,
    length: 0,
    bom: 0,
    completed: None,
  }
}

///|
/// Feed only new text, in order. None means more input is needed. Pass
/// eof=true on the last chunk if the header has no record terminator.
/// Success returns the cumulative header length (including the optional BOM)
/// and ignores any following data. Use a new scanner for each input.
pub fn HeaderScanner::feed(
  self : HeaderScanner,
  chunk : String,
  eof~ : Bool = false,
) -> Int32? raise HeaderError {
  if self.completed is Some(length) {
    return Some(length)
  }
  let result = self.scan(chunk, eof, _ => (), () => ())
  self.completed = result
  result
}

///|
fn HeaderScanner::scan(
  self : HeaderScanner,
  input : String,
  eof : Bool,
  write_char : (Char) -> Unit,
  finish_field : () -> Unit,
) -> Int32? raise HeaderError {
  let mut state = self.state
  let mut length = self.length
  let mut bom = self.bom
  let separator = self.separator
  for ch in input {
    if length == 0 && bom == 0 && ch == '\u{feff}' {
      bom = 1
      continue
    }
    if ch == '\u{0000}' {
      raise NulInHeader(length + 1)
    }
    if ch == '\r' || ch == '\n' {
      if state is Quoted {
        write_char(ch)
        length += 1
        continue
      }
      guard length > 0 else { raise EmptyHeader }
      finish_field()
      return Some(length + bom)
    }
    length += 1
    if ch == separator && !(state is Quoted) {
      finish_field()
      state = Start
      continue
    }
    state = match state {
      Start if ch == '"' => Quoted
      Start | Unquoted => {
        if ch == '"' {
          raise UnexpectedQuote(length)
        }
        write_char(ch)
        Unquoted
      }
      Quoted if ch == '"' => AfterQuote
      Quoted => {
        write_char(ch)
        Quoted
      }
      AfterQuote if ch == '"' => {
        write_char(ch)
        Quoted
      }
      AfterQuote => raise TextAfterQuote(length)
    }
  }
  guard eof else {
    self.state = state
    self.length = length
    self.bom = bom
    return None
  }
  guard length > 0 else { raise EmptyHeader }
  if state is Quoted {
    raise UnclosedQuote
  }
  finish_field()
  Some(length + bom)
}

///|
/// Parse only the first logical record, including CSV quoting and an optional BOM.
/// Column names retain their original case and whitespace.
pub fn parse_header(
  input : String,
  delimiter : Delimiter,
) -> Array[String] raise HeaderError {
  let fields : Array[String] = []
  let mut field = StringBuilder()
  ignore(
    HeaderScanner::new(delimiter).scan(
      input,
      true,
      ch => field.write_char(ch),
      () => {
        fields.push(field.to_string())
        field = StringBuilder()
      },
    ),
  )
  fields
}

///|
/// Return the consumed length in Unicode scalars including any leading BOM
/// and excluding the record terminator.
/// Set eof=false for a bounded prefix that may have been cut off mid-record.
pub fn header_length(
  input : String,
  delimiter : Delimiter,
  eof~ : Bool,
) -> Int32 raise HeaderError {
  match HeaderScanner::new(delimiter).feed(input, eof~) {
    Some(length) => length
    None => raise IncompleteHeader
  }
}
