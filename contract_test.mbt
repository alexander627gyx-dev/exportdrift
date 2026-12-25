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
fn versioned_contract(version : String) -> String {
  "{\"version\":\{version},\"delimiter\":\"comma\",\"columns\":[{\"name\":\"id\",\"aliases\":[],\"required\":true}],\"allow_extra\":false,\"enforce_order\":true}"
}

///|
test "reject incompatible versions before decoding a different schema" {
  for version in ["2", "2.0", "20e-1", "-1"] {
    let source = "{\"version\":\{version},\"fields\":[]}"
    let result = Ok(@exportdrift.parse_contract(source)) catch { e => Err(e) }
    assert_true(
      result
      is Err(
        @exportdrift.InvalidContract("only contract version 1 is supported"),
      ),
    )
  }
}

///|
test "version 1 accepts equivalent JSON numbers without accepting rounding" {
  for
    version in [
      "1", "1.00", "10e-1", "0.01E+2", "100.00E-0002", "0.10e+0001", "1e-000",
    ] {
    let contract = @exportdrift.parse_contract(versioned_contract(version))
    assert_eq(contract.version, 1)
  }
  for version in ["1.0000000000000001", "0.99999999999999999"] {
    let rejected = try {
      ignore(@exportdrift.parse_contract(versioned_contract(version)))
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
test "version stays exact beyond the floating point parser's exponent cap" {
  let zeros = "0".repeat(99999)
  // These values are exactly 10 and 1 respectively, despite similar prefixes.
  let ten = versioned_contract("0.\{zeros}1e100001")
  let one = versioned_contract("0.\{zeros}01e100001")
  assert_true(
    (Ok(@exportdrift.parse_contract(ten)) catch { e => Err(e) })
    is Err(@exportdrift.InvalidContract(_)),
  )
  assert_eq(@exportdrift.parse_contract(one).version, 1)
}

///|
test "version rejects zero, negative numbers and large exponent shifts" {
  for
    literal in [
      "0", "-0", "-1", "1e-1", "0e123", "10e+1", "1e99999999", "1e2147483648", "1e-2147483649",
    ] {
    let result = Ok(@exportdrift.parse_contract(versioned_contract(literal))) catch {
      e => Err(e)
    }
    assert_true(result is Err(_), msg=literal)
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
test "Unicode whitespace alone cannot name a column or alias" {
  let original = @exportdrift.snapshot_header(["id"], Comma)
  for blank in ["\u{3000}", "\u{a0}", "\u{b}", " \t\u{2003}\u{2028}"] {
    assert_true(
      (Ok(@exportdrift.snapshot_header([blank], Comma)) catch { e => Err(e) })
      is Err(InvalidContract(_)),
    )
    let contract = {
      ..original,
      columns: [{ ..original.columns[0], aliases: [blank], }],
    }
    assert_true(
      (Ok(@exportdrift.parse_contract(contract.to_json().stringify())) catch {
        e => Err(e)
      })
      is Err(@exportdrift.InvalidContract(_)),
    )
  }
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
test "declarations identify aliases on either side of a collision" {
  let base = @exportdrift.snapshot_header(["id", "total"], Comma)
  for
    pair in [
      (["total"], "column 2, first declared in column 1, alias 1"),
      (["id"], "column 1, alias 1, first declared in column 1"),
      (
        ["ID", "编号", "编号"],
        "column 1, alias 3, first declared in column 1, alias 2",
      ),
      (["ID", " "], "column 1, alias 2"),
    ] {
    let (aliases, location) = pair
    let contract = {
      ..base,
      columns: [{ ..base.columns[0], aliases, }, base.columns[1]],
    }
    let message = try {
      contract.validate()
      ""
    } catch {
      @exportdrift.InvalidContract(detail) => detail
    }
    assert_true(message.has_suffix("(\{location})"), msg=message)
  }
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
  assert_eq(
    message, "column names and aliases must not contain NUL (column 1, alias 1)",
  )
}

///|
test "prepared contract snapshots isolate nested aliases and column replacement" {
  let original = versioned_contract("1").replace(old="[]", new="[\"key\"]")
  let prepared = @exportdrift.PreparedContract::parse(original)
  let before = prepared.fingerprint()
  let snapshot = prepared.contract()
  snapshot.columns[0].aliases.push("added")
  assert_eq(prepared.contract().columns[0].aliases, ["key"])
  snapshot.columns[0] = { name: "changed", required: false, aliases: [], }
  assert_eq(prepared.fingerprint(), before)
  assert_eq(prepared.check_header(["key"]).mapping[0].name, "id")
  assert_eq(prepared.reorder_csv("key\n42"), "id\r\n42\r\n")
}

///|
test "contract audit reports unsupported versions before looking for v1 columns" {
  for version in ["2", "20e-1", "1.0000000000000001"] {
    let result = Ok(
      @exportdrift.audit_contract_json("{\"version\":\{version},\"fields\":[]}"),
    ) catch {
      e => Err(e)
    }
    assert_true(
      result
      is Err(
        @exportdrift.InvalidContract("only contract version 1 is supported"),
      ),
    )
  }
  ignore(@exportdrift.audit_contract_json(versioned_contract("0.01e2")))
}
