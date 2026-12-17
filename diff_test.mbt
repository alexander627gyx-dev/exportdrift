///|
fn base_v1_contract() -> @exportdrift.Contract {
  {
    version: 1,
    delimiter: "comma",
    columns: [
      {
        name: "transaction_id",
        aliases: ["交易编号", "Payment ID"],
        required: true,
      },
      { name: "amount", aliases: ["金额"], required: true, },
      { name: "settled_at", aliases: ["入账日期"], required: true, },
      { name: "note", aliases: ["备注"], required: false, },
    ],
    allow_extra: true,
    enforce_order: false,
  }
}

///|
test "identical contracts report zero changes and compatible verdict" {
  let c = base_v1_contract()
  let diff = @exportdrift.diff_contracts(c, c)
  assert_false(diff.is_breaking())
  assert_false(diff.needs_review())
  assert_eq(diff.summary.overall_impact, Compatible)
  assert_eq(diff.summary.total_changes, 0)
  assert_true(diff.changes.is_empty())
  assert_true(diff.format_text().contains("COMPATIBLE"))
}

///|
test "compatible evolution: optional field added, required relaxed, alias added, and alias-backed rename" {
  let old_c = base_v1_contract()
  let new_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [
      // Confirmed rename: transaction_id -> payment_id while retaining old canonical name as alias
      {
        name: "payment_id",
        aliases: ["transaction_id", "交易编号", "Payment ID"],
        required: true,
      },
      { name: "amount", aliases: ["金额", "Amount CNY"], required: true, },
      { name: "settled_at", aliases: ["入账日期"], required: false, },
      { name: "note", aliases: ["备注"], required: false, },
      { name: "currency", aliases: ["币种"], required: false, },
    ],
    allow_extra: true,
    enforce_order: false,
  }
  let diff = @exportdrift.diff_contracts(old_c, new_c)
  assert_false(diff.is_breaking())
  assert_false(diff.needs_review())
  assert_eq(diff.summary.overall_impact, Compatible)
  assert_true(
    diff.changes.any(fn(c) { c.kind is FieldRenamed && c.impact is Compatible }),
  )
  assert_true(
    diff.changes.any(fn(c) { c.kind is FieldAdded && c.impact is Compatible }),
  )
  assert_true(
    diff.changes.any(fn(c) {
      c.kind is RequiredChanged && c.impact is Compatible
    }),
  )
  assert_true(
    diff.changes.any(fn(c) { c.kind is AliasAdded && c.impact is Compatible }),
  )

  // Same evolution evaluated for DownstreamConsumer direction is breaking (old consumer doesn't know payment_id / optional settled_at).
  let downstream = @exportdrift.diff_contracts(
    old_c,
    new_c,
    direction=DownstreamConsumer,
  )
  assert_true(downstream.is_breaking())
  assert_eq(downstream.summary.direction, DownstreamConsumer)
}

///|
test "breaking changes: delimiter, stricter flags, required field added, alias removed, alias reassigned, and order" {
  let old_c = base_v1_contract()
  let new_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "semicolon",
    columns: [
      { name: "amount", aliases: ["金额", "Payment ID"], required: true, },
      { name: "transaction_id", aliases: [], required: true, },
      { name: "settled_at", aliases: ["入账日期"], required: true, },
      { name: "note", aliases: ["备注"], required: true, },
      { name: "tenant_id", aliases: [], required: true, },
    ],
    allow_extra: false,
    enforce_order: true,
  }
  let diff = @exportdrift.diff_contracts(old_c, new_c)
  assert_true(diff.is_breaking())
  assert_eq(diff.summary.overall_impact, Breaking)

  let kinds = diff.changes.map(fn(c) { c.kind })
  assert_true(kinds.contains(DelimiterChanged))
  assert_true(kinds.contains(AllowExtraChanged))
  assert_true(kinds.contains(EnforceOrderChanged))
  assert_true(kinds.contains(FieldAdded))
  assert_true(kinds.contains(RequiredChanged))
  assert_true(kinds.contains(AliasRemoved))
  assert_true(kinds.contains(AliasReassigned))
  assert_true(kinds.contains(FieldOrderChanged))
}

///|
test "uncertain renames emit RenameCandidate without wrongly confirming FieldRenamed" {
  let old_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [
      { name: "user_id", aliases: [], required: true, },
      { name: "amount", aliases: [], required: true, },
    ],
    allow_extra: true,
    enforce_order: false,
  }
  let new_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [
      { name: "userId", aliases: [], required: false, },
      { name: "amount", aliases: [], required: true, },
    ],
    allow_extra: true,
    enforce_order: false,
  }
  let diff = @exportdrift.diff_contracts(old_c, new_c)
  // No explicit alias overlap -> must NOT claim FieldRenamed; instead keep FieldRemoved + FieldAdded + RenameCandidate.
  assert_false(diff.changes.any(fn(c) { c.kind is FieldRenamed }))
  assert_true(diff.changes.any(fn(c) { c.kind is FieldRemoved }))
  assert_true(diff.changes.any(fn(c) { c.kind is FieldAdded }))
  assert_true(
    diff.changes.any(fn(c) {
      c.kind is RenameCandidate &&
      c.impact is ManualReview &&
      c.fields == ["user_id", "userId"]
    }),
  )
  assert_true(diff.needs_review())
  assert_false(diff.is_breaking())
  assert_eq(diff.summary.overall_impact, ManualReview)
}

///|
test "confirmed rename without retaining old canonical name is breaking for existing exports" {
  let old_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [{ name: "tx_id", aliases: ["交易号"], required: true, }],
    allow_extra: false,
    enforce_order: true,
  }
  let new_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [
      { name: "transaction_id", aliases: ["交易号"], required: true, },
    ],
    allow_extra: false,
    enforce_order: true,
  }
  let diff = @exportdrift.diff_contracts(old_c, new_c)
  assert_true(diff.is_breaking())
  assert_true(
    diff.changes.any(fn(c) {
      c.kind is FieldRenamed &&
      c.impact is Breaking &&
      c.fields == ["tx_id", "transaction_id"]
    }),
  )
}

///|
test "diff_contract_json produces deterministic round-trippable JSON and readable text" {
  let old_json = base_v1_contract().to_json().stringify()
  let new_c = { ..base_v1_contract(), allow_extra: false, }
  let new_json = new_c.to_json().stringify()
  let d1 = @exportdrift.diff_contract_json(old_json, new_json)
  let d2 = @exportdrift.diff_contract_json(old_json, new_json)
  assert_eq(d1, d2)
  let encoded = d1.to_json().stringify(indent=2)
  let decoded : @exportdrift.ContractDiff = @json.from_json(
    @json.parse(encoded, reject_duplicate_keys=true),
  )
  assert_eq(decoded, d1)
  let text = d1.format_text()
  assert_true(text.contains("BREAKING"))
  assert_true(text.contains("allow_extra_changed"))
  assert_true(text.contains("migration:"))
}
