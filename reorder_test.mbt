///|
fn reorderer(delimiter : String) -> @exportdrift.PreparedContract raise {
  let source = { ..import_contract(), delimiter, enforce_order: true, }
  @exportdrift.PreparedContract::parse(source.to_json().stringify())
}

///|
test "optional quoting never makes a normalized row exceed its input cap" {
  let contract = reorderer("comma")
  for
    pair in [
      ("1,\u{feff}z", "\u{feff}z,1"),
      ("1,\u{feff}", "\u{feff},1"),
      (",\u{feff}", "\"\u{feff}\","),
      ("\"\",\u{feff}", "\"\u{feff}\","),
    ] {
    let (input, expected) = pair
    let writer = contract.reorderer(record_limit=6)
    let prefix = writer.feed("amount,id\n" + input)
    let output = prefix + writer.feed("", eof=true)
    assert_eq(output, "id,amount\r\n\{expected}\r\n")
    assert_eq(contract.reorderer(record_limit=6).feed(output, eof=true), output)
  }
  let single = @exportdrift.snapshot_header(["id"], Comma)
  let prepared = @exportdrift.PreparedContract::parse(
    single.to_json().stringify(),
  )
  let blank = prepared.reorderer(record_limit=1).feed("id\n\n", eof=true)
  assert_eq(blank, "id\r\n\r\n")
}

///|
test "stream splits preserve BOM, quoted separators, escaped quotes, CRLF and the last field" {
  let contract = reorderer("comma")
  let csv = "\u{feff}\"Total\",记录编号\r\n\"1,\r\n2\",\"🧾\"\"中\"\r\n0,\r3,\u{feff}A\n4,"
  let expected = "id,amount\r\n\"🧾\"\"中\",\"1,\r\n2\"\r\n,0\r\n\"\u{feff}A\",3\r\n,4\r\n"
  for i in 0..<=csv.char_length() {
    let cut = csv.offset_of_nth_char(i).unwrap_or(csv.length())
    let stream = contract.reorderer()
    let first = stream.feed(csv[:cut].to_owned())
    assert_eq(stream.feed(""), "")
    let last = stream.feed(csv[cut:].to_owned(), eof=true)
    assert_eq(first + last, expected, msg="split \{i}")
  }
  let stream = contract.reorderer()
  let out = StringBuilder()
  for ch in csv {
    out.write_string(stream.feed(ch.to_string()))
  }
  out.write_string(stream.feed("", eof=true))
  assert_eq(out.to_string(), expected)
  let closed = Ok(stream.feed("x")) catch { e => Err(e) }
  assert_true(closed is Err(InvalidRecord(_, _)))
}

///|
test "stream byte caps count embedded newlines, quotes and Unicode across chunks" {
  let contract = reorderer("comma")
  let stream = contract.reorderer(header_limit=9, record_limit=10)
  assert_eq(stream.feed("id,amount\r"), "id,amount\r\n")
  assert_eq(stream.feed("\n\"🧾\r"), "")
  assert_eq(stream.feed("\n\",1\r\n"), "\"🧾\r\n\",1\r\n")
  assert_eq(stream.feed("\"🧾\r\n\",1"), "")
  let too_long = Ok(stream.feed("2\n")) catch { e => Err(e) }
  assert_true(too_long is Err(InvalidRecord(3, _)))
  let closed = Ok(stream.feed("ok,1")) catch { e => Err(e) }
  assert_true(closed is Err(InvalidRecord(_, "normalizer is closed")))
}

///|
test "normalize repairs strict order without losing extras, multiline data or Unicode" {
  let contract = reorderer("comma")
  let input = "\u{feff}aux,Total,记录编号,\"a,b\"\r\n🧾,001.20,\"a\"\"b\",\"x\r\ny\"\n,0, 2 ,"
  assert_false(contract.check_csv(input).compatible)
  let normalized = contract.reorder_csv(input)
  assert_eq(
    normalized, "id,amount,aux,\"a,b\"\r\n\"a\"\"b\",001.20,🧾,\"x\r\ny\"\r\n 2 ,0,,\r\n",
  )
  assert_true(contract.check_csv(normalized).compatible)
  assert_eq(contract.reorder_csv(normalized), normalized)
}

///|
test "normalization respects alternate separators, canonical quoting and data BOMs" {
  for item in [("semicolon", ";"), ("tab", "\t")] {
    let (delimiter, sep) = item
    let source = {
      ..import_contract(),
      delimiter,
      columns: [
        { name: "名\{sep}称", aliases: ["id"], required: true, },
        { name: "A\"B", aliases: ["amount"], required: true, },
      ],
    }
    let contract = @exportdrift.PreparedContract::parse(
      source.to_json().stringify(),
    )
    let normalized = contract.reorder_csv(
      "amount\{sep}id\r\u{feff}10\{sep}🧾\r\"x\ny\"\{sep}\u{feff}值",
    )
    assert_eq(
      normalized,
      "\"名\{sep}称\"\{sep}\"A\"\"B\"\r\n🧾\{sep}\u{feff}10\r\n\"\u{feff}值\"\{sep}\"x\ny\"\r\n",
    )
    assert_eq(contract.reorder_csv(normalized), normalized)
  }
}

///|
test "optional omission, empty records and header-only inputs are distinct" {
  let source = @exportdrift.snapshot_header(["id"], Comma)
  let contract = @exportdrift.PreparedContract::parse(
    source.to_json().stringify(),
  )
  assert_eq(contract.reorder_csv("id"), "id\r\n")
  assert_eq(contract.reorder_csv("id\n\n\"\"\n"), "id\r\n\"\"\r\n\"\"\r\n")
  let optional = {
    ..source,
    columns: [{ name: "id", aliases: [], required: false, }],
    allow_extra: true,
  }
  let open = @exportdrift.PreparedContract::parse(
    optional.to_json().stringify(),
  )
  let rejected = Ok(open.reorder_csv("x,y\n1,2")) catch { e => Err(e) }
  assert_true(rejected is Err(UnsafeHeader(_)))
}

///|
test "normalize rejects unsafe mappings even if order could be repaired" {
  let contract = reorderer("comma")
  for header in ["Total,id,Record ID", "amount,id,x,x", "id", "id,amount, "] {
    let result = Ok(contract.reorder_csv(header)) catch { e => Err(e) }
    assert_true(result is Err(UnsafeHeader({ compatible: false, .. })))
  }
  let strict = @exportdrift.PreparedContract::parse(
    @exportdrift.snapshot_header(["id"], Comma).to_json().stringify(),
  )
  let extra = Ok(strict.reorder_csv("id,new")) catch { e => Err(e) }
  assert_true(extra is Err(UnsafeHeader(_)))
}

///|
test "bad widths, quotes and NUL report logical record numbers" {
  let contract = reorderer("comma")
  let prefix = "id,amount\n\"a\nb\",2\r\n"
  for row in ["a", "a,b,c", "a,\"b", "ab\"c,2", "\"ab\"x,2", "\u{0},1", "\n"] {
    let result = Ok(contract.reorder_csv(prefix + row)) catch { e => Err(e) }
    assert_true(result is Err(InvalidRecord(3, _)))
  }
  let invalid = Ok(contract.reorder_csv("")) catch { e => Err(e) }
  assert_true(invalid is Err(InvalidRecord(1, _)))
}
