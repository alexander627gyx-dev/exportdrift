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
