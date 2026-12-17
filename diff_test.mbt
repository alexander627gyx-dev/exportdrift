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
test "compatible evolution when allow_extra=false: optional field added, required relaxed, alias added, and alias-backed rename" {
  let old_c = { ..base_v1_contract(), allow_extra: false, }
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
    allow_extra: false,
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

  // With allow_extra=true on the old contract, adding aliases or renaming to a
  // brand-new canonical name requires manual review because historical exports
  // may already contain those names as extra columns and trigger ambiguous_column.
  let old_loose = base_v1_contract()
  let new_loose = { ..new_c, allow_extra: true, }
  let loose_diff = @exportdrift.diff_contracts(old_loose, new_loose)
  assert_false(loose_diff.is_breaking())
  assert_true(loose_diff.needs_review())
  assert_eq(loose_diff.summary.overall_impact, ManualReview)
  assert_true(
    loose_diff.changes.any(fn(c) {
      c.kind is AliasAdded && c.impact is ManualReview
    }),
  )
  assert_true(
    loose_diff.changes.any(fn(c) {
      c.kind is FieldRenamed && c.impact is ManualReview
    }),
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

///|
test "adding alias with allow_extra=true is ManualReview and matches real CSV ambiguity" {
  let old_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [{ name: "id", aliases: [], required: true, }],
    allow_extra: true,
    enforce_order: false,
  }
  let new_c : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [{ name: "id", aliases: ["order_id"], required: true, }],
    allow_extra: true,
    enforce_order: false,
  }
  // Cross-validate against the concrete real-world CSV header "id,order_id".
  let csv = "id,order_id\n1,2\n"
  let old_rep = @exportdrift.PreparedContract::parse(
    old_c.to_json().stringify(),
  ).check_csv(csv)
  assert_true(old_rep.compatible)
  let new_rep = @exportdrift.PreparedContract::parse(
    new_c.to_json().stringify(),
  ).check_csv(csv)
  assert_false(new_rep.compatible)
  assert_true(new_rep.issues.any(fn(i) { i.code == "ambiguous_column" }))

  // ExistingExports must NOT claim Compatible — it must require manual review.
  let existing = @exportdrift.diff_contracts(
    old_c,
    new_c,
    direction=ExistingExports,
  )
  assert_false(existing.is_breaking())
  assert_true(existing.needs_review())
  assert_eq(existing.summary.overall_impact, ManualReview)
  assert_true(
    existing.changes.any(fn(c) {
      c.kind is AliasAdded &&
      c.impact is ManualReview &&
      c.detail.contains("ambiguous_column")
    }),
  )

  // DownstreamConsumer must classify adding an unknown alias as Breaking.
  let downstream = @exportdrift.diff_contracts(
    old_c,
    new_c,
    direction=DownstreamConsumer,
  )
  assert_true(downstream.is_breaking())
  assert_eq(downstream.summary.overall_impact, Breaking)

  // When old_c has allow_extra=false, adding an alias cannot collide with any
  // previously valid export and remains provably Compatible for ExistingExports.
  let strict_old = { ..old_c, allow_extra: false, }
  let strict_new = { ..new_c, allow_extra: false, }
  let safe_diff = @exportdrift.diff_contracts(
    strict_old,
    strict_new,
    direction=ExistingExports,
  )
  assert_eq(safe_diff.summary.overall_impact, Compatible)
}

///|
fn collect_candidate_names(
  old_c : @exportdrift.Contract,
  new_c : @exportdrift.Contract,
) -> Array[String] {
  let names : Array[String] = []
  let add = fn(s : String) { if !names.contains(s) { names.push(s) } }
  for col in old_c.columns {
    add(col.name)
    for a in col.aliases {
      add(a)
    }
  }
  for col in new_c.columns {
    add(col.name)
    for a in col.aliases {
      add(a)
    }
  }
  add("extra_z")
  names
}

///|
fn assert_diff_soundness(
  old_c : @exportdrift.Contract,
  new_c : @exportdrift.Contract,
  direction : @exportdrift.CompatibilityDirection,
) -> Unit raise {
  let diff = @exportdrift.diff_contracts(old_c, new_c, direction~)
  if diff.summary.overall_impact != Compatible {
    return
  }
  let old_p = @exportdrift.PreparedContract::parse(old_c.to_json().stringify())
  let new_p = @exportdrift.PreparedContract::parse(new_c.to_json().stringify())
  let names = collect_candidate_names(old_c, new_c)
  let check_pair = fn(header : Array[String]) -> Unit raise {
    let header_str = header.join(",")
    match direction {
      ExistingExports =>
        if old_p.check_header(header).compatible {
          assert_true(
            new_p.check_header(header).compatible,
            msg="ExistingExports soundness violation for header \{header_str}",
          )
        }
      DownstreamConsumer =>
        if new_p.check_header(header).compatible {
          assert_true(
            old_p.check_header(header).compatible,
            msg="DownstreamConsumer soundness violation for header \{header_str}",
          )
        }
    }
  }
  let n = names.length()
  // Test all 1-, 2-, and 3-column distinct permutations from the name universe.
  for i = 0; i < n; i = i + 1 {
    check_pair([names[i]])
    for j = 0; j < n; j = j + 1 {
      if j == i {
        continue
      }
      check_pair([names[i], names[j]])
      for k = 0; k < n; k = k + 1 {
        if k == i || k == j {
          continue
        }
        check_pair([names[i], names[j], names[k]])
      }
    }
  }
}

///|
test "combinatorial soundness: every Compatible verdict preserves validity of all tested headers in both directions" {
  let bools = [false, true]
  let mut checked_pairs = 0
  let mut compatible_verdicts = 0
  for old_extra in bools {
    for new_extra in bools {
      for old_order in bools {
        for new_order in bools {
          for req in bools {
            let base : @exportdrift.Contract = {
              version: 1,
              delimiter: "comma",
              columns: [
                { name: "id", aliases: ["uid"], required: req, },
                { name: "amt", aliases: [], required: false, },
              ],
              allow_extra: old_extra,
              enforce_order: old_order,
            }
            let mutations : Array[@exportdrift.Contract] = [
              // 1. Add alias to id
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "id", aliases: ["uid", "order_id"], required: req, },
                  { name: "amt", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 2. Remove alias from id
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "id", aliases: [], required: req, },
                  { name: "amt", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 3. Add optional column without alias
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "id", aliases: ["uid"], required: req, },
                  { name: "amt", aliases: [], required: false, },
                  { name: "note", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 4. Add optional column WITH alias
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "id", aliases: ["uid"], required: req, },
                  { name: "amt", aliases: [], required: false, },
                  { name: "note", aliases: ["memo"], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 5. Remove optional column amt
              {
                version: 1,
                delimiter: "comma",
                columns: [{ name: "id", aliases: ["uid"], required: req, }],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 6. Rename id -> uid (promoting existing alias, retaining id)
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "uid", aliases: ["id"], required: req, },
                  { name: "amt", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 7. Rename id -> uid (promoting existing alias, dropping id)
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "uid", aliases: [], required: req, },
                  { name: "amt", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 8. Rename id -> new_id (brand new name, retaining id & uid)
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "new_id", aliases: ["id", "uid"], required: req, },
                  { name: "amt", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 9. Flip required on id
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "id", aliases: ["uid"], required: !req, },
                  { name: "amt", aliases: [], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 10. Reorder columns [amt, id]
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "amt", aliases: [], required: false, },
                  { name: "id", aliases: ["uid"], required: req, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
              // 11. Reassign alias uid from id to amt
              {
                version: 1,
                delimiter: "comma",
                columns: [
                  { name: "id", aliases: [], required: req, },
                  { name: "amt", aliases: ["uid"], required: false, },
                ],
                allow_extra: new_extra,
                enforce_order: new_order,
              },
            ]
            for next_c in mutations {
              for
                dir in [
                  @exportdrift.ExistingExports,
                  @exportdrift.DownstreamConsumer,
                ] {
                checked_pairs += 1
                let d = @exportdrift.diff_contracts(base, next_c, direction=dir)
                if d.summary.overall_impact == Compatible {
                  compatible_verdicts += 1
                }
                assert_diff_soundness(base, next_c, dir)
              }
            }
          }
        }
      }
    }
  }
  assert_true(checked_pairs > 500)
  // Ensure we did not become trivially overly conservative: provably safe cases remain Compatible.
  assert_true(compatible_verdicts > 50)
}

///|
test "diff covers multi-way alias overlap candidates, downstream required removal, and all text labels" {
  // Multi-way shared alias overlap across 2 old and 2 new columns produces RenameCandidate, not confirmed FieldRenamed.
  let old_multi : @exportdrift.Contract = {
    version: 1,
    delimiter: "comma",
    columns: [
      { name: "old_a", aliases: ["shared_1"], required: true, },
      { name: "old_b", aliases: ["shared_2"], required: true, },
    ],
    allow_extra: false,
    enforce_order: true,
  }
  let new_multi : @exportdrift.Contract = {
    version: 1,
    delimiter: "semicolon",
    columns: [
      { name: "new_x", aliases: ["shared_1", "shared_2"], required: true, },
      { name: "new_y", aliases: ["old_a", "old_b"], required: false, },
    ],
    allow_extra: true,
    enforce_order: false,
  }
  let multi_diff = @exportdrift.diff_contracts(
    old_multi,
    new_multi,
    direction=DownstreamConsumer,
  )
  assert_true(multi_diff.is_breaking())
  assert_true(
    multi_diff.changes.any(fn(c) {
      c.kind is RenameCandidate && c.detail.contains("ambiguous shared alias")
    }),
  )
  assert_true(
    multi_diff.changes.any(fn(c) {
      c.kind is FieldRemoved && c.impact is Breaking
    }),
  )
  let text = multi_diff.format_text()
  assert_true(text.contains("delimiter_changed"))
  assert_true(text.contains("enforce_order_changed"))
  assert_true(text.contains("alias_reassigned"))
  assert_eq(@exportdrift.ChangeImpact::Compatible.label(), "compatible")
  assert_eq(@exportdrift.ChangeImpact::ManualReview.label(), "manual_review")
  assert_eq(@exportdrift.ChangeImpact::Breaking.label(), "breaking")
}
