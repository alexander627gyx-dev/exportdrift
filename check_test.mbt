///|
fn import_contract() -> Contract {
  {
    version: 1,
    delimiter: "comma",
    columns: [
      { name: "id", aliases: ["Record ID", "记录编号"], required: true },
      { name: "amount", aliases: ["Total"], required: true },
      { name: "note", aliases: [], required: false },
    ],
    allow_extra: true,
    enforce_order: false,
  }
}

///|
test "allowed aliases bind to canonical columns; optional fields may be absent" {
  let report = check_header(import_contract(), ["记录编号", "Total", "Currency"])
  assert_true(report.compatible)
  assert_eq(report.mapping, [
    { name: "id", observed: "记录编号", index: 0 },
    { name: "amount", observed: "Total", index: 1 },
  ])
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "extra_column", "alias_used", "alias_used",
  ])
}

///|
test "required columns missing and aliases competing are reported together" {
  let report = check_header(import_contract(), ["id", "Record ID"])
  assert_false(report.compatible)
  assert_true(report.mapping.is_empty())
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "ambiguous_column", "missing_required",
  ])
  assert_eq(report.issues[0].indices, [0, 1])
}

///|
test "duplicate and blank columns fail even if extras are allowed" {
  let report = check_header(import_contract(), ["id", "amount", " ", "X", "X"])
  assert_false(report.compatible)
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "blank_header", "extra_column", "duplicate_header", "extra_column",
  ])
}

///|
test "a duplicate canonical name does not produce a trusted binding" {
  let report = check_header(import_contract(), ["id", "amount", "id"])
  assert_false(report.compatible)
  assert_eq(report.mapping.map(fn(binding) { binding.name }), ["amount"])
  assert_eq(report.issues.map(fn(issue) { issue.code }), [
    "duplicate_header", "ambiguous_column",
  ])
}
