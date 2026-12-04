///|
test "read only the first record" {
  assert_eq(parse_header("id,amount\r\n3,10\r\n", Comma), ["id", "amount"])
}

///|
test "support semicolon and tab exports" {
  assert_eq(parse_header("id;amount", Semicolon), ["id", "amount"])
  assert_eq(parse_header("id\tamount", Tab), ["id", "amount"])
}

///|
test "keep the original case and whitespace" {
  assert_eq(parse_header("ID,Amount ", Comma), ["ID", "Amount "])
}

///|
test "parse quoted separators, escaped quotes and a quoted CRLF" {
  assert_eq(
    parse_header("\u{feff}\"项目,名称\",\"a\"\"b\",\"x\r\ny\"\r\n\"bad row", Comma),
    ["项目,名称", "a\"b", "x\r\ny"],
  )
}

///|
test "reject malformed or interrupted headers" {
  assert_true((try? parse_header("a\"b,c", Comma)) is Err(UnexpectedQuote(2)))
  assert_true((try? parse_header("\"a\"b,c", Comma)) is Err(TextAfterQuote(4)))
  assert_true((try? parse_header("\"a,b", Comma)) is Err(UnclosedQuote))
  assert_true((try? parse_header("\u{feff}\r\nx", Comma)) is Err(EmptyHeader))
  assert_true((try? parse_header("a\u{0000},b", Comma)) is Err(NulInHeader(2)))
  assert_true((try? header_length("a,b", Comma, eof=false)) is Err(IncompleteHeader))
  assert_eq(header_length("🧾,b\nignored", Comma, eof=false), 3)
}
