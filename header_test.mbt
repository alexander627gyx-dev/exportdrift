///|
test "read only the first record" {
  assert_eq(@exportdrift.parse_header("id,amount\r\n3,10\r\n", Comma), [
    "id", "amount",
  ])
}

///|
test "support semicolon and tab exports" {
  assert_eq(@exportdrift.parse_header("id;amount", Semicolon), ["id", "amount"])
  assert_eq(@exportdrift.parse_header("id\tamount", Tab), ["id", "amount"])
}

///|
test "keep the original case and whitespace" {
  assert_eq(@exportdrift.parse_header("ID,Amount ", Comma), ["ID", "Amount "])
}

///|
test "parse quoted separators, escaped quotes and a quoted CRLF" {
  assert_eq(
    @exportdrift.parse_header(
      "\u{feff}\"项目,名称\",\"a\"\"b\",\"x\r\ny\"\r\n\"bad row",
      Comma,
    ),
    ["项目,名称", "a\"b", "x\r\ny"],
  )
}

///|
test "reject malformed or interrupted headers" {
  let bad_quote = Ok(@exportdrift.parse_header("a\"b,c", Comma)) catch {
    e => Err(e)
  }
  let after_quote = Ok(@exportdrift.parse_header("\"a\"b,c", Comma)) catch {
    e => Err(e)
  }
  let unclosed = Ok(@exportdrift.parse_header("\"a,b", Comma)) catch {
    e => Err(e)
  }
  let empty = Ok(@exportdrift.parse_header("\u{feff}\r\nx", Comma)) catch {
    e => Err(e)
  }
  let nul = Ok(@exportdrift.parse_header("a\u{0000},b", Comma)) catch {
    e => Err(e)
  }
  let incomplete = Ok(@exportdrift.header_length("a,b", Comma, eof=false)) catch {
    e => Err(e)
  }
  assert_true(bad_quote is Err(UnexpectedQuote(2)))
  assert_true(after_quote is Err(TextAfterQuote(4)))
  assert_true(unclosed is Err(UnclosedQuote))
  assert_true(empty is Err(EmptyHeader))
  assert_true(nul is Err(NulInHeader(2)))
  assert_true(incomplete is Err(IncompleteHeader))
  assert_eq(@exportdrift.header_length("🧾,b\nignored", Comma, eof=false), 3)
}
