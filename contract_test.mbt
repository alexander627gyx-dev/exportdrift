///|
test "snapshot creates a strict and round-trippable JSON contract" {
  let original = @exportdrift.snapshot_header(["记录", "amount"], Semicolon)
  let restored = @exportdrift.parse_contract(original.to_json().stringify())
  assert_eq(restored, original)
  assert_true(restored.enforce_order)
  assert_false(restored.allow_extra)
  assert_eq(restored.separator(), Semicolon)
}

///|
test "parse a contract with a single leading byte order mark" {
  let original = @exportdrift.snapshot_header(["id"], Comma)
  let json = original.to_json().stringify()
  assert_eq(@exportdrift.parse_contract("\u{feff}\{json}"), original)
  assert_true(
    (Ok(@exportdrift.parse_contract("\u{feff}\u{feff}\{json}")) catch {
      e => Err(e)
    })
    is Err(_),
  )
}

///|
test "version 1 accepts equivalent JSON numbers without accepting rounding" {
  let input = fn(version : String) {
    "{\"version\":\{version},\"delimiter\":\"comma\",\"columns\":[{\"name\":\"id\",\"aliases\":[],\"required\":true}],\"allow_extra\":false,\"enforce_order\":true}"
  }
  for version in ["1", "1.00", "10e-1", "0.01E+2"] {
    assert_eq(@exportdrift.parse_contract(input(version)).version, 1)
  }
  for version in ["1.0000000000000001", "0.99999999999999999"] {
    let rejected = try {
      ignore(@exportdrift.parse_contract(input(version)))
      false
    } catch {
      @exportdrift.InvalidContract(message) =>
        message == "only contract version 1 is supported"
      error => raise error
    }
    assert_true(rejected)
  }
}

///|
test "blank names and duplicate sample columns cannot form a contract" {
  assert_true(
    (Ok(@exportdrift.snapshot_header([" "], Comma)) catch { e => Err(e) })
    is Err(_),
  )
  assert_true(
    (Ok(@exportdrift.snapshot_header(["id", "id"], Comma)) catch {
      e => Err(e)
    })
    is Err(_),
  )
  assert_true(
    (Ok(@exportdrift.snapshot_header([], Comma)) catch { e => Err(e) })
    is Err(_),
  )
}

///|
test "duplicate aliases and version mismatches are rejected" {
  let original = @exportdrift.snapshot_header(["id", "amount"], Comma)
  let alias_collision = {
    ..original,
    columns: [
      { name: "id", aliases: ["amount"], required: true, },
      original.columns[1],
    ],
  }
  let old_version = { ..original, version: 2, }
  let bad_separator = { ..original, delimiter: "pipe", }
  assert_true((Ok(alias_collision.validate()) catch { e => Err(e) }) is Err(_))
  assert_true((Ok(old_version.validate()) catch { e => Err(e) }) is Err(_))
  assert_true((Ok(bad_separator.validate()) catch { e => Err(e) }) is Err(_))
  assert_true(
    (Ok(@exportdrift.parse_contract("{\"version\":1}")) catch { e => Err(e) })
    is Err(_),
  )
}

///|
test "contract validation rejects NUL in an alias after a Unicode scalar" {
  let original = @exportdrift.snapshot_header(["id"], Comma)
  let contract = {
    ..original,
    columns: [{ ..original.columns[0], aliases: ["🧾\u{0000}备注"], }],
  }
  let message = try {
    contract.validate()
    ""
  } catch {
    @exportdrift.InvalidContract(message) => message
  }
  assert_eq(message, "column names and aliases must not contain NUL (column 1)")
}
