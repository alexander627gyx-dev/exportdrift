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
