///|
fn import_contract() -> @exportdrift.Contract {
  {
    version: 1,
    delimiter: "comma",
    columns: [
      { name: "id", aliases: ["Record ID", "记录编号"], required: true, },
      { name: "amount", aliases: ["Total"], required: true, },
      { name: "note", aliases: [], required: false, },
    ],
    allow_extra: true,
    enforce_order: false,
  }
}

///|
test "prepared contracts reuse the index without retaining previous matches" {
  let source = { ..import_contract(), delimiter: "tab", enforce_order: true, }
  let prepared = @exportdrift.PreparedContract::parse(
    "\u{feff}" + source.to_json().stringify(),
  )
  assert_eq(prepared.separator(), Tab)
  for
    header in [
      ["id", "amount", "note"],
      ["Record ID", "id", "id"],
      ["Total", "记录编号", "other"],
      [],
      ["记录编号", "Total"],
    ] {
    let expected = @exportdrift.check_header(source, header)
    let actual = prepared.check_header(header)
    assert_eq(actual.to_json().stringify(), expected.to_json().stringify())
    // Callers own their reports. Editing one cannot alter subsequent checks.
    actual.mapping.clear()
    actual.issues.clear()
  }
  assert_true(prepared.check_header(["id", "Total"]).compatible)
}

///|
test "prepared CSV checks isolate malformed inputs and preserve drift reports" {
  let source = { ..import_contract(), delimiter: "semicolon", }
  let prepared = @exportdrift.PreparedContract::parse(
    source.to_json().stringify(),
  )
  let inputs = [
    "id;amount", "\"id;amount", "id", "", "\u{feff}\"Total\";记录编号;\"a;\nb\"\r\n\"unfinished data",
  ]
  let results = inputs.map(csv => {
    Ok(prepared.check_csv(csv)) catch {
      e => Err(e)
    }
  })
  assert_true(results[0] is Ok({ compatible: true, .. }))
  assert_true(results[1] is Err(UnclosedQuote))
  guard results[2] is Ok(drift) else { fail("expected a drift report") }
  assert_false(drift.compatible)
  assert_eq(drift.issues.map(i => i.code), ["missing_required"])
  assert_true(results[3] is Err(EmptyHeader))
  guard results[4] is Ok(report) else { fail("expected a valid export") }
  let expected = prepared.check_header(["Total", "记录编号", "a;\nb"])
  assert_true(report.compatible)
  assert_eq(report.to_json().stringify(), expected.to_json().stringify())
}

///|
test "ordinary contract checks still validate edits to alias arrays" {
  let source = import_contract()
  let prepared = @exportdrift.PreparedContract::parse(
    source.to_json().stringify(),
  )
  source.columns[0].aliases.push("amount")
  let bad = Ok(@exportdrift.check_header(source, ["id", "amount"])) catch {
    e => Err(e)
  }
  assert_true(bad is Err(InvalidContract(_)))
  assert_true(prepared.check_header(["id", "amount"]).compatible)
  let invalid = Ok(
    @exportdrift.PreparedContract::parse(source.to_json().stringify()),
  ) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(@exportdrift.InvalidContract(_)))
}

///|
test "every field permutation maps by name and only strict order blocks reordering" {
  let source = import_contract()
  let canonical = ["id", "amount", "note"]
  let observed = ["Record ID", "Total", "note"]
  for enforce in [true, false] {
    let contract = { ..source, enforce_order: enforce, }
    let prepared = @exportdrift.PreparedContract::parse(
      contract.to_json().stringify(),
    )
    for
      order in [
        [0, 1, 2],
        [0, 2, 1],
        [1, 0, 2],
        [1, 2, 0],
        [2, 0, 1],
        [2, 1, 0],
        [0, 1],
        [1, 0],
      ] {
      let header = ["metadata"]
      for id in order {
        header.push(observed[id])
        header.push("extra-\{id}")
      }
      let report = prepared.check_header(header)
      let ordered = order == [0, 1] || order == [0, 1, 2]
      assert_eq(report.compatible, !enforce || ordered)
      assert_eq(report.mapping.length(), order.length())
      for position, id in order {
        let binding = report.mapping[id]
        assert_eq(binding.name, canonical[id])
        assert_eq(binding.index, position * 2 + 1)
        assert_eq(header[binding.index], observed[id])
      }
      let changes = report.issues.filter(issue => issue.code == "order_changed")
      assert_eq(changes.is_empty(), ordered)
      if !ordered {
        assert_eq(changes.length(), 1)
        assert_eq(changes[0].blocking, enforce)
      }
    }
  }
}

///|
test "allowed aliases bind to canonical columns; optional fields may be absent" {
  let report = @exportdrift.check_header(import_contract(), [
    "记录编号", "Total", "Currency",
  ])
  assert_true(report.compatible)
  assert_eq(report.mapping, [
    { name: "id", observed: "记录编号", index: 0, },
    { name: "amount", observed: "Total", index: 1, },
  ])
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "extra_column", "alias_used", "alias_used",
  ])
}

///|
test "required columns missing and aliases competing are reported together" {
  let report = @exportdrift.check_header(import_contract(), [
    "id", "Record ID", "记录编号",
  ])
  assert_false(report.compatible)
  assert_true(report.mapping.is_empty())
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "ambiguous_column", "missing_required",
  ])
  assert_eq(report.issues[0].indices, [0, 1, 2])
}

///|
test "duplicate and blank columns fail even if extras are allowed" {
  let report = @exportdrift.check_header(import_contract(), [
    "id", "amount", " ", "X", "X",
  ])
  assert_false(report.compatible)
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "blank_header", "extra_column", "duplicate_header", "extra_column",
  ])
}

///|
test "blank extras block import without trimming real names" {
  let padded = "\u{3000}id\u{a0}"
  let report = @exportdrift.check_header(import_contract(), [
    "id", "amount", "\u{3000}\u{a0}", padded,
  ])
  assert_false(report.compatible)
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "blank_header", "extra_column",
  ])
  assert_eq(report.issues[0].indices, [2])
  assert_eq(report.issues[1].name, padded)
  assert_eq(report.mapping[0].index, 0)
}

///|
test "empty headers fail even when every declared column is optional" {
  let contract = {
    ..import_contract(),
    columns: [{ name: "note", aliases: [], required: false, }],
  }
  let report = @exportdrift.check_header(contract, [])
  assert_false(report.compatible)
  assert_eq(report.issues.map(fn(issue) { issue.code }), ["empty_header"])
}

///|
test "direct library calls reject NUL in an extra header column" {
  let report = @exportdrift.check_header(import_contract(), [
    "id", "amount", "memo\u{0000}",
  ])
  assert_false(report.compatible)
  assert_eq(report.issues.map(fn(issue) { issue.code }), ["nul_header"])
  assert_eq(report.issues[0].indices, [2])
}

///|
test "duplicates point to the first exact spelling even among competing aliases" {
  let prepared = @exportdrift.PreparedContract::parse(
    import_contract().to_json().stringify(),
  )
  let report = prepared.check_header([
    "Record ID", "extra", "id", "记录编号", "amount", "id", "Record ID", "记录编号",
    "extra", "id",
  ])
  let duplicates = report.issues.filter(i => i.code == "duplicate_header")
  assert_eq(duplicates.map(i => i.indices), [
    [2, 5],
    [0, 6],
    [3, 7],
    [1, 8],
    [2, 9],
  ])
  assert_eq(report.issues.map(i => i.code), [
    "extra_column", "duplicate_header", "duplicate_header", "duplicate_header", "duplicate_header",
    "extra_column", "duplicate_header", "ambiguous_column",
  ])
  assert_eq(report.issues[7].indices, [0, 2, 3, 5, 6, 7, 9])
  assert_false(report.compatible)
  assert_eq(report.mapping.map(b => b.name), ["amount"])
  assert_true(
    prepared.check_header(["Record ID", "amount", "extra"]).compatible,
  )
}

///|
test "a duplicate canonical name does not produce a trusted binding" {
  let report = @exportdrift.check_header(import_contract(), [
    "id", "amount", "id",
  ])
  assert_false(report.compatible)
  assert_eq(report.mapping.map(fn(binding) { binding.name }), ["amount"])
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "duplicate_header", "ambiguous_column",
  ])
}

///|
test "relative order is checked after alias matching and optional omissions" {
  let contract = import_contract()
  let unordered = ["Total", "Record ID", "vendor"]
  let relaxed = @exportdrift.check_header(contract, unordered)
  assert_true(relaxed.compatible)
  assert_eq(relaxed.issues[3].code, "order_changed")
  assert_eq(relaxed.issues[3].indices, [0])

  let strict = @exportdrift.check_header(
    { ..contract, enforce_order: true, },
    unordered,
  )
  assert_false(strict.compatible)
  assert_eq(strict.mapping.map(fn(binding) { binding.index }), [1, 0])
}

///|
test "extra columns may appear between ordered fields only under an open contract" {
  let contract = { ..import_contract(), enforce_order: true, }
  let header = ["id", "currency", "amount"]
  assert_true(@exportdrift.check_header(contract, header).compatible)
  let report = @exportdrift.check_header(
    { ..contract, allow_extra: false, },
    header,
  )
  assert_false(report.compatible)
  assert_eq(report.issues.map(fn(issue) { issue.code }), ["extra_column"])
}
