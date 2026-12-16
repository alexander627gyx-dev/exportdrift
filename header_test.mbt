///|
test "header errors expose usable descriptions and character locations" {
  let errors = [
    ("abc\"", true, "unexpected quote at position 4"),
    ("\"abcd\"x", true, "unexpected text after a closing quote at position 7"),
    ("\u{0}", true, "NUL in the CSV header at position 1"),
    ("", true, "the CSV header is empty"),
    ("\"a", true, "the CSV header has an unclosed quote"),
    ("id", false, "the available prefix ends before the CSV header"),
  ]
  for pair in errors {
    let (csv, eof, expected) = pair
    let description = try {
      ignore(@exportdrift.header_length(csv, Comma, eof~))
      ""
    } catch {
      error => error.description()
    }
    assert_eq(description, expected)
  }
}

///|
test "quoted names round trip for every separator and prefix boundary" {
  let fields = ["编号", "a,b;c\td", "🧾\"ID\"", "line\r\nbreak", " last "]
  let escaped = fields.map(fn(field) {
    let inner = field.replace_all(old="\"", new="\"\"")
    "\"\{inner}\""
  })
  for delimiter in [@exportdrift.Comma, Semicolon, Tab] {
    let record = "\u{feff}" + escaped.join(delimiter.character().to_string())
    let complete = record + "\r\n\"unclosed data"
    assert_eq(@exportdrift.parse_header(complete, delimiter), fields)
    assert_eq(@exportdrift.parse_header(record, delimiter), fields)
    assert_eq(
      @exportdrift.header_length(complete, delimiter, eof=false),
      record.char_length(),
    )
    let prefix = StringBuilder()
    for ch in record {
      prefix.write_char(ch)
      let result = Ok(
        @exportdrift.header_length(prefix.to_string(), delimiter, eof=false),
      ) catch {
        e => Err(e)
      }
      assert_true(result is Err(IncompleteHeader))
    }
  }
}

///|
test "incremental scanner preserves CSV grammar at every split point" {
  for delimiter in [@exportdrift.Comma, Semicolon, Tab] {
    let sep = delimiter.character().to_string()
    let record = "\u{feff}\"中🧾\r\n\"\"a\"\{sep}id\{sep}"
    let input = record + "\r\nignored\""
    let expected = Some(record.char_length())
    for i in 0..<=input.char_length() {
      let offset = input.offset_of_nth_char(i).unwrap_or(input.length())
      let scanner = @exportdrift.HeaderScanner::new(delimiter)
      let first = scanner.feed(input[:offset].to_owned())
      assert_eq(first, if i > record.char_length() { expected } else { None })
      assert_eq(scanner.feed(input[offset:].to_owned(), eof=true), expected)
      assert_eq(scanner.feed("\u{0}"), expected)
    }
    let scanner = @exportdrift.HeaderScanner::new(delimiter)
    for ch in record {
      assert_eq(scanner.feed(ch.to_string()), None)
    }
    assert_eq(scanner.feed("", eof=true), expected)
  }
}

///|
test "incremental diagnostics use global positions and only skip the first BOM" {
  let scanner = @exportdrift.HeaderScanner::new(Comma)
  assert_eq(scanner.feed("\u{feff}"), None)
  assert_eq(scanner.feed("🧾,\u{feff}"), None)
  let quote = Ok(scanner.feed("\"")) catch { e => Err(e) }
  assert_true(quote is Err(UnexpectedQuote(4)))
  let quoted = @exportdrift.HeaderScanner::new(Comma)
  assert_eq(quoted.feed("\"a\n"), None)
  assert_eq(quoted.feed("\""), None)
  let extra = Ok(quoted.feed("x")) catch { e => Err(e) }
  assert_true(extra is Err(TextAfterQuote(5)))
  let partial = @exportdrift.HeaderScanner::new(Comma)
  assert_eq(partial.feed("\"id"), None)
  let unfinished = Ok(partial.feed("", eof=true)) catch { e => Err(e) }
  assert_true(unfinished is Err(UnclosedQuote))
}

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
test "positions exclude a leading BOM while the consumed length includes it" {
  let prefix = "\u{feff}中🧾"
  assert_eq(@exportdrift.header_length(prefix + "\n", Comma, eof=false), 3)
  let quote = Ok(@exportdrift.parse_header(prefix + "\"", Comma)) catch {
    e => Err(e)
  }
  let nul = Ok(@exportdrift.header_length(prefix + "\u{0}", Comma, eof=false)) catch {
    e => Err(e)
  }
  let suffix = Ok(@exportdrift.parse_header("\u{feff}\"金额\"🧾", Comma)) catch {
    e => Err(e)
  }
  assert_true(quote is Err(UnexpectedQuote(3)))
  assert_true(nul is Err(NulInHeader(3)))
  assert_true(suffix is Err(TextAfterQuote(5)))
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
