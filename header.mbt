///|
pub(all) enum Delimiter {
  Comma
  Semicolon
  Tab
} derive(Eq, Show)

///|
pub fn Delimiter::character(self : Delimiter) -> Char {
  match self {
    Comma => ','
    Semicolon => ';'
    Tab => '\t'
  }
}

///|
pub suberror HeaderError {
  EmptyHeader
} derive(Eq, Show)

///|
/// Break the first record into column names. Columns are matched exactly.
pub fn parse_header(input : String, delimiter : Delimiter) -> Array[String] raise HeaderError {
  let fields : Array[String] = []
  let mut field = StringBuilder::new()
  let mut has_input = false
  for ch in input {
    if ch == '\r' || ch == '\n' {
      break
    }
    has_input = true
    if ch == delimiter.character() {
      fields.push(field.to_string())
      field = StringBuilder::new()
    } else {
      field.write_char(ch)
    }
  }
  guard has_input else { raise EmptyHeader }
  fields.push(field.to_string())
  fields
}
