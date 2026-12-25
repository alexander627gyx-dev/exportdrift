///|
fn normalize_identifier(name : String) -> String {
  let buf = StringBuilder()
  for ch in name {
    if ch == '_' || ch == '-' || ch == ' ' || ch == '.' {
      continue
    }
    buf.write_char(ascii_lower(ch))
  }
  buf.to_string()
}

///|
fn column_all_names(col : Column) -> Array[String] {
  let names : Array[String] = [col.name]
  for a in col.aliases {
    names.push(a)
  }
  names
}

///|
fn shared_names(
  col : Column,
  other : PreparedContract,
  index : Int32,
) -> Array[String] {
  column_all_names(col).filter(name => other.owners.get(name) == Some(index))
}

///|
fn rename_candidate_reason(
  old_idx : Int32,
  old_col : Column,
  new_idx : Int32,
  new_col : Column,
  single_swap : Bool,
  na : Array[Char],
  nb : Array[Char],
) -> String? {
  if !na.is_empty() && na == nb {
    return Some("normalized column names match (\{String::from_array(na)})")
  }
  let max_len = na.length().max(nb.length())
  if max_len >= 4 {
    let limit = (max_len / 3).max(2)
    let dist = bounded_distance(na, nb, limit)
    if dist <= limit {
      return Some(
        "column names are lexically close (edit distance \{dist} between normalized names)",
      )
    }
  }
  if single_swap && old_idx == new_idx {
    return Some(
      "sole removed and added column occupy the same schema position (\{old_idx + 1})",
    )
  }
  if old_idx == new_idx && old_col.required == new_col.required {
    return Some(
      "same schema position (\{old_idx + 1}) and identical required flag (\{old_col.required})",
    )
  }
  None
}

///|
/// Compare two contracts structurally and classify every change by compatibility impact.
/// Both contracts are validated before diffing. Output ordering is deterministic.
pub fn diff_contracts(
  old_contract : Contract,
  new_contract : Contract,
  direction~ : CompatibilityDirection = ExistingExports,
) -> ContractDiff raise ContractError {
  let old_prep = old_contract.prepare()
  let new_prep = new_contract.prepare()
  let changes : Array[ContractChange] = []
  let (source, target) = match direction {
    ExistingExports => (old_contract, new_contract)
    DownstreamConsumer => (new_contract, old_contract)
  }

  // 1. Contract-level configuration changes (delimiter, allow_extra, enforce_order).
  if old_contract.delimiter != new_contract.delimiter {
    changes.push({
      kind: DelimiterChanged,
      impact: Breaking,
      fields: [],
      detail: "delimiter changed from \"\{old_contract.delimiter}\" to \"\{new_contract.delimiter}\"",
      migration: "coordinate exporter delimiter switch or normalize files with the new separator before validation",
      old_value: Some(old_contract.delimiter),
      new_value: Some(new_contract.delimiter),
    })
  }

  if old_contract.allow_extra != new_contract.allow_extra {
    let (impact, migration) = match (direction, new_contract.allow_extra) {
      (ExistingExports, false) =>
        (
          Breaking,
          "ensure existing exports drop undeclared columns or declare them in the contract before disabling allow_extra",
        )
      (ExistingExports, true) =>
        (
          Compatible,
          "no action required for existing exports; verify downstream importers ignore unexpected extra columns",
        )
      (DownstreamConsumer, true) =>
        (
          Breaking,
          "new exports with extra columns will fail older consumers; strip extra columns before downstream delivery",
        )
      (DownstreamConsumer, false) =>
        (
          Compatible,
          "new exports are stricter than the old consumer and remain compatible",
        )
    }
    changes.push({
      kind: AllowExtraChanged,
      impact,
      fields: [],
      detail: "allow_extra changed from \{old_contract.allow_extra} to \{new_contract.allow_extra}",
      migration,
      old_value: Some(old_contract.allow_extra.to_string()),
      new_value: Some(new_contract.allow_extra.to_string()),
    })
  }

  if old_contract.enforce_order != new_contract.enforce_order {
    let (impact, migration) = match (direction, new_contract.enforce_order) {
      _ if target.columns.length() == 1 =>
        (
          ChangeImpact::Compatible,
          "a single declared column has no relative ordering constraint",
        )
      _ if target.enforce_order &&
        !source.allow_extra &&
        !has_order_pair(old_prep, new_prep) =>
        (
          Compatible,
          "fewer than two fields can participate in ordering because the source forbids extra columns",
        )
      (ExistingExports, true) =>
        (
          Breaking,
          "reorder existing exports to match canonical column order before enabling enforce_order",
        )
      (ExistingExports, false) =>
        (Compatible, "relaxed ordering constraint keeps existing exports valid")
      (DownstreamConsumer, false) =>
        (
          Breaking,
          "reordered new exports will fail older consumers that still enforce order; normalize column order before delivery",
        )
      (DownstreamConsumer, true) =>
        (
          Compatible,
          "stricter ordering on new exports remains compatible with older consumers",
        )
    }
    changes.push({
      kind: EnforceOrderChanged,
      impact,
      fields: [],
      detail: "enforce_order changed from \{old_contract.enforce_order} to \{new_contract.enforce_order}",
      migration,
      old_value: Some(old_contract.enforce_order.to_string()),
      new_value: Some(new_contract.enforce_order.to_string()),
    })
  }

  // 2. Match columns: first exact canonical name matches, then unambiguous
  //    alias-backed confirmed renames.
  let old_count = old_contract.columns.length()
  let new_count = new_contract.columns.length()
  let old_to_new = FixedArray::make(old_count, -1)
  let new_to_old = FixedArray::make(new_count, -1)
  for oi, col in old_contract.columns {
    if new_prep.canonical_index(col.name) is Some(ni) {
      old_to_new[oi] = ni
      new_to_old[ni] = oi
    }
  }

  let unmatched_old : Array[Int32] = []
  for oi = 0; oi < old_count; oi = oi + 1 {
    if old_to_new[oi] < 0 {
      unmatched_old.push(oi)
    }
  }
  // Each spelling has one owner per contract. Track distinct neighbours,
  // not spelling counts: several shared aliases may describe one rename.
  let old_links = FixedArray::make(old_count, -1)
  let new_links = FixedArray::make(new_count, -1)
  fn link(links : FixedArray[Int32], index : Int32, owner : Int32) -> Unit {
    if links[index] == -1 {
      links[index] = owner
    } else if links[index] != owner {
      links[index] = -2 // multiple owners
    }
  }
  for oi in unmatched_old {
    for name in column_all_names(old_contract.columns[oi]) {
      if new_prep.owners.get(name) is Some(ni) && new_to_old[ni] < 0 {
        link(old_links, oi, ni)
        link(new_links, ni, oi)
      }
    }
  }

  let confirmed_renames : Array[(Int32, Int32)] = []
  for oi in unmatched_old {
    let ni = old_links[oi]
    if ni >= 0 && new_links[ni] == oi {
      old_to_new[oi] = ni
      new_to_old[ni] = oi
      confirmed_renames.push((oi, ni))
    }
  }

  // 3. Emit confirmed renames (in old contract order).
  for pair in confirmed_renames {
    let (oi, ni) = pair
    let old_col = old_contract.columns[oi]
    let new_col = new_contract.columns[ni]
    let old_preserved = new_col.aliases.contains(old_col.name)
    let new_known_to_old = old_col.aliases.contains(new_col.name)
    let overlap = shared_names(old_col, new_prep, ni)
    let (impact, migration) = match direction {
      ExistingExports =>
        if !old_preserved {
          (
            ChangeImpact::Breaking,
            "add \"\{old_col.name}\" to aliases of \"\{new_col.name}\" so existing exports using the previous header keep passing",
          )
        } else if old_contract.allow_extra &&
          !old_prep.owners.contains(new_col.name) {
          (
            ChangeImpact::ManualReview,
            "old contract has allow_extra=true; existing exports containing both \"\{old_col.name}\" and extra column \"\{new_col.name}\" will fail with ambiguous_column — verify no historical export emits both names before rollout",
          )
        } else {
          (
            ChangeImpact::Compatible,
            "old canonical name \"\{old_col.name}\" is retained as an alias of \"\{new_col.name}\" and cannot collide with undeclared extra columns",
          )
        }
      DownstreamConsumer =>
        if !new_known_to_old {
          (
            ChangeImpact::Breaking,
            "older consumers do not recognize \"\{new_col.name}\"; update consumers or normalize headers back to \"\{old_col.name}\"",
          )
        } else if new_contract.allow_extra &&
          !new_prep.owners.contains(old_col.name) {
          (
            ChangeImpact::ManualReview,
            "new contract has allow_extra=true; new exports containing both \"\{new_col.name}\" and extra column \"\{old_col.name}\" will trigger ambiguous_column in older consumers",
          )
        } else {
          (
            ChangeImpact::Compatible,
            "new canonical name \"\{new_col.name}\" was already an alias of \"\{old_col.name}\" in the old contract and cannot collide with extra columns",
          )
        }
    }
    changes.push({
      kind: FieldRenamed,
      impact,
      fields: [old_col.name, new_col.name],
      detail: "confirmed rename from \"\{old_col.name}\" to \"\{new_col.name}\" via shared name(s): " +
      overlap.join(", "),
      migration,
      old_value: Some(old_col.name),
      new_value: Some(new_col.name),
    })
  }

  // 4. Emit removed and added columns that remain unmatched.
  let remaining_removed : Array[Int32] = []
  for oi = 0; oi < old_count; oi = oi + 1 {
    if old_to_new[oi] < 0 {
      remaining_removed.push(oi)
      let col = old_contract.columns[oi]
      let (impact, detail, migration) = match direction {
        ExistingExports =>
          if !new_contract.allow_extra {
            (
              Breaking,
              "column \"\{col.name}\" was removed while new contract sets allow_extra=false",
              "remove \"\{col.name}\" from upstream exports, keep it as optional, or enable allow_extra",
            )
          } else {
            (
              ManualReview,
              "column \"\{col.name}\" was removed (allow_extra=true permits it as extra, but canonical mapping is dropped)",
              "confirm downstream importers no longer read \"\{col.name}\" from the mapping",
            )
          }
        DownstreamConsumer =>
          if col.required {
            (
              ChangeImpact::Breaking,
              "required column \"\{col.name}\" was removed; new exports may omit a column required by older consumers",
              "keep supplying \"\{col.name}\" until downstream consumers migrate to the new contract",
            )
          } else if new_contract.allow_extra &&
            (!col.aliases.is_empty() || old_contract.enforce_order) {
            (
              ChangeImpact::ManualReview,
              "optional column \"\{col.name}\" was removed while new contract sets allow_extra=true; new exports emitting \"\{col.name}\" or its legacy aliases as extra columns may trigger ambiguous_column or order_changed in older consumers",
              "confirm new exports do not emit removed column names/aliases as extras, or upgrade downstream consumers first",
            )
          } else {
            (
              ChangeImpact::Compatible,
              "optional column \"\{col.name}\" was removed",
              "no action needed for consumers that already treat \"\{col.name}\" as optional",
            )
          }
      }
      changes.push({
        kind: FieldRemoved,
        impact,
        fields: [col.name],
        detail,
        migration,
        old_value: Some(col.name),
        new_value: None,
      })
    }
  }

  let remaining_added : Array[Int32] = []
  for ni = 0; ni < new_count; ni = ni + 1 {
    if new_to_old[ni] < 0 {
      remaining_added.push(ni)
      let col = new_contract.columns[ni]
      let (impact, detail, migration) = match direction {
        ExistingExports =>
          if col.required {
            (
              ChangeImpact::Breaking,
              "new required column \"\{col.name}\" was added",
              "mark \"\{col.name}\" optional during rollout or backfill it in all existing exports before enforcing",
            )
          } else if old_contract.allow_extra &&
            (!col.aliases.is_empty() || new_contract.enforce_order) {
            let hazard = if !col.aliases.is_empty() &&
              new_contract.enforce_order {
              "ambiguous_column or order_changed"
            } else if !col.aliases.is_empty() {
              "ambiguous_column"
            } else {
              "order_changed"
            }
            (
              ChangeImpact::ManualReview,
              "new optional column \"\{col.name}\" was added while old contract had allow_extra=true; existing exports that already used \"\{col.name}\" or its aliases as extra columns may fail with \{hazard}",
              "audit existing exports for extra columns colliding with \"\{col.name}\" or its aliases before rollout",
            )
          } else {
            (
              ChangeImpact::Compatible,
              "new optional column \"\{col.name}\" was added",
              "safe rollout; upstream exporters may adopt \"\{col.name}\" incrementally",
            )
          }
        DownstreamConsumer =>
          if !old_contract.allow_extra {
            (
              Breaking,
              "new column \"\{col.name}\" was added while old consumers set allow_extra=false",
              "strip \"\{col.name}\" when exporting for old consumers or upgrade consumers first",
            )
          } else {
            (
              Compatible,
              "new column \"\{col.name}\" was added and old consumers allow extra columns",
              "older consumers will ignore \"\{col.name}\" as an extra column",
            )
          }
      }
      changes.push({
        kind: FieldAdded,
        impact,
        fields: [col.name],
        detail,
        migration,
        old_value: None,
        new_value: Some(col.name),
      })
    }
  }

  // 5. Emit rename candidates for uncertain pairs (never silently inferred as confirmed).
  let single_swap = remaining_removed.length() == 1 &&
    remaining_added.length() == 1
  let added_names = if remaining_removed.is_empty() {
    []
  } else {
    remaining_added.map(ni => {
      normalize_identifier(new_contract.columns[ni].name).to_array()
    })
  }
  for oi in remaining_removed {
    if remaining_added.is_empty() {
      break
    }
    let old_col = old_contract.columns[oi]
    let old_name = normalize_identifier(old_col.name).to_array()
    for j, ni in remaining_added {
      let new_col = new_contract.columns[ni]
      // Also flag ambiguous multi-way alias overlaps as candidates needing manual review.
      let overlap = if old_links[oi] == -1 || new_links[ni] == -1 {
        []
      } else {
        shared_names(old_col, new_prep, ni)
      }
      let reason = if !overlap.is_empty() {
        Some(
          "ambiguous shared alias/name overlap (" +
          overlap.join(", ") +
          ") across multiple columns",
        )
      } else {
        rename_candidate_reason(
          oi,
          old_col,
          ni,
          new_col,
          single_swap,
          old_name,
          added_names[j],
        )
      }
      if reason is Some(why) {
        changes.push({
          kind: RenameCandidate,
          impact: ManualReview,
          fields: [old_col.name, new_col.name],
          detail: "possible rename from \"\{old_col.name}\" to \"\{new_col.name}\": \{why}",
          migration: "confirm whether \"\{old_col.name}\" was renamed to \"\{new_col.name}\"; if so, add \"\{old_col.name}\" to aliases of \"\{new_col.name}\"",
          old_value: Some(old_col.name),
          new_value: Some(new_col.name),
        })
      }
    }
  }

  // 6. Compare matched columns: required transitions and per-field alias changes.
  for oi = 0; oi < old_count; oi = oi + 1 {
    let ni = old_to_new[oi]
    if ni < 0 {
      continue
    }
    let old_col = old_contract.columns[oi]
    let new_col = new_contract.columns[ni]

    if old_col.required != new_col.required {
      let (impact, migration) = match (direction, new_col.required) {
        _ if !source.can_omit_column() =>
          (
            ChangeImpact::Compatible,
            "every accepted nonempty header already contains the sole declared column",
          )
        (ExistingExports, true) =>
          (
            Breaking,
            "ensure all existing exports include \"\{new_col.name}\" before making it required",
          )
        (ExistingExports, false) =>
          (
            Compatible,
            "making \"\{new_col.name}\" optional relaxes validation for existing exports",
          )
        (DownstreamConsumer, false) =>
          (
            Breaking,
            "new exports may omit \"\{new_col.name}\" which older consumers still require; fill a default or keep exporting it",
          )
        (DownstreamConsumer, true) =>
          (
            Compatible,
            "requiring \"\{new_col.name}\" guarantees older consumers receive it",
          )
      }
      changes.push({
        kind: RequiredChanged,
        impact,
        fields: [new_col.name],
        detail: "column \"\{new_col.name}\" required changed from \{old_col.required} to \{new_col.required}",
        migration,
        old_value: Some(old_col.required.to_string()),
        new_value: Some(new_col.required.to_string()),
      })
    }

    // Alias additions on matched column (ignore old canonical name demoted to alias,
    // which is already represented by FieldRenamed, unless needed for clarity).
    for alias_name in new_col.aliases {
      if !old_prep.owners.contains(alias_name) {
        let (impact, detail, migration) = match direction {
          ExistingExports =>
            if old_contract.allow_extra {
              let hazard = if new_contract.enforce_order {
                "ambiguous_column or order_changed"
              } else {
                "ambiguous_column"
              }
              (
                ChangeImpact::ManualReview,
                "alias \"\{alias_name}\" added to column \"\{new_col.name}\" while old contract had allow_extra=true (existing CSVs containing \"\{alias_name}\" as an extra column alongside \"\{old_col.name}\" or out of order may fail with \{hazard})",
                "verify no existing exports already emit \"\{alias_name}\" as an extra column alongside \"\{old_col.name}\" (or its aliases) before enabling this alias",
              )
            } else {
              (
                ChangeImpact::Compatible,
                "alias \"\{alias_name}\" added to column \"\{new_col.name}\"",
                "adding alias \"\{alias_name}\" to \"\{new_col.name}\" accepts additional header spellings without breaking existing exports",
              )
            }
          DownstreamConsumer =>
            (
              ChangeImpact::Breaking,
              "alias \"\{alias_name}\" added to column \"\{new_col.name}\"",
              "older consumers do not recognize new alias \"\{alias_name}\"; normalize headers to \"\{old_col.name}\" before downstream import",
            )
        }
        changes.push({
          kind: AliasAdded,
          impact,
          fields: [new_col.name],
          detail,
          migration,
          old_value: None,
          new_value: Some(alias_name),
        })
      }
    }

    // Alias removals on matched column (skip if promoted to the new canonical name
    // or reassigned to another column, which is reported below as AliasReassigned).
    for alias_name in old_col.aliases {
      if !new_prep.owners.contains(alias_name) {
        let (impact, detail, migration) = match direction {
          ExistingExports =>
            (
              ChangeImpact::Breaking,
              "alias \"\{alias_name}\" removed from column \"\{new_col.name}\"",
              "keep alias \"\{alias_name}\" on \"\{new_col.name}\" until all producers stop emitting that header",
            )
          DownstreamConsumer =>
            if new_contract.allow_extra {
              let hazard = if old_contract.enforce_order {
                "ambiguous_column or order_changed"
              } else {
                "ambiguous_column"
              }
              (
                ChangeImpact::ManualReview,
                "alias \"\{alias_name}\" removed from column \"\{new_col.name}\" while new contract sets allow_extra=true (new exports emitting \"\{alias_name}\" as an extra column may trigger \{hazard} in older consumers)",
                "ensure new exports do not emit removed alias \"\{alias_name}\" as an extra column before upgrading older consumers",
              )
            } else {
              (
                ChangeImpact::Compatible,
                "alias \"\{alias_name}\" removed from column \"\{new_col.name}\"",
                "removing alias \"\{alias_name}\" narrows new exports to names still understood by older consumers",
              )
            }
        }
        changes.push({
          kind: AliasRemoved,
          impact,
          fields: [new_col.name],
          detail,
          migration,
          old_value: Some(alias_name),
          new_value: None,
        })
      }
    }
  }

  // 7. Detect global name/alias reassignment across different columns.
  //    Iterate deterministically over old contract names in schema declaration order.
  for oi, old_col in old_contract.columns {
    for name in column_all_names(old_col) {
      if new_prep.owners.get(name) is Some(ni) {
        let mapped_old = new_to_old[ni]
        if mapped_old != oi {
          let new_owner = new_contract.columns[ni].name
          changes.push({
            kind: AliasReassigned,
            impact: Breaking,
            fields: [old_col.name, new_owner],
            detail: "name or alias \"\{name}\" moved from column \"\{old_col.name}\" to \"\{new_owner}\"",
            migration: "avoid reusing \"\{name}\" across different canonical fields; choose a distinct name or migrate producers atomically",
            old_value: Some(old_col.name),
            new_value: Some(new_owner),
          })
        }
      }
    }
  }

  // 8. Detect relative column order changes among matched columns.
  // Both endpoints of an inversion are affected. Ignore additions and
  // removals, which can shift absolute indices without changing order.
  let crossed = FixedArray::make(old_count, false)
  let mut min_after = new_count
  for oi = old_count - 1; oi >= 0; oi = oi - 1 {
    let ni = old_to_new[oi]
    if ni >= 0 {
      crossed[oi] = ni > min_after
      min_after = min_after.min(ni)
    }
  }
  let mut max_before = -1
  let reordered_fields : Array[String] = []
  for oi, ni in old_to_new {
    if ni >= 0 {
      if crossed[oi] || ni < max_before {
        reordered_fields.push(new_contract.columns[ni].name)
      }
      max_before = max_before.max(ni)
    }
  }
  if !reordered_fields.is_empty() {
    let enforced = match direction {
      ExistingExports => new_contract.enforce_order
      DownstreamConsumer => old_contract.enforce_order
    }
    let (impact, migration) = if enforced {
      (
        ChangeImpact::Breaking,
        "column order changed while enforce_order is enabled; disable enforce_order or normalize column order before validation",
      )
    } else {
      (
        ChangeImpact::Compatible,
        "relative column order changed, but enforce_order is false so matching by name remains compatible",
      )
    }
    let old_order_cols : Array[String] = []
    for oi, ni in old_to_new {
      if ni >= 0 {
        old_order_cols.push(old_contract.columns[oi].name)
      }
    }
    let new_order_cols : Array[String] = []
    for ni = 0; ni < new_count; ni = ni + 1 {
      if new_to_old[ni] >= 0 {
        new_order_cols.push(new_contract.columns[ni].name)
      }
    }
    changes.push({
      kind: FieldOrderChanged,
      impact,
      fields: reordered_fields,
      detail: "relative column order changed for: " +
      reordered_fields.join(", "),
      migration,
      old_value: Some(old_order_cols.join(", ")),
      new_value: Some(new_order_cols.join(", ")),
    })
  }

  let mut breaking = 0
  let mut manual_review = 0
  let mut compatible = 0
  for change in changes {
    match change.impact {
      Breaking => breaking += 1
      ManualReview => manual_review += 1
      Compatible => compatible += 1
    }
  }
  let overall_impact = if breaking > 0 {
    Breaking
  } else if manual_review > 0 {
    ManualReview
  } else {
    Compatible
  }
  {
    summary: {
      direction,
      overall_impact,
      breaking,
      manual_review,
      compatible,
      total_changes: changes.length(),
    },
    changes,
  }
}

///|
/// Parse two contract JSON strings and compute their structured compatibility diff.
pub fn diff_contract_json(
  old_json : String,
  new_json : String,
  direction~ : CompatibilityDirection = ExistingExports,
) -> ContractDiff raise {
  let old_contract = parse_contract(old_json)
  let new_contract = parse_contract(new_json)
  diff_contracts(old_contract, new_contract, direction~)
}

///|
// Return the exact edit distance up to limit, otherwise limit + 1.
// Strip equal ends, then visit only the band a qualifying edit can reach.
fn bounded_distance(a : Array[Char], b : Array[Char], limit : Int32) -> Int32 {
  let (longer, shorter) = if a.length() >= b.length() { (a, b) } else { (b, a) }
  let mut m = longer.length()
  let mut n = shorter.length()
  let beyond = limit + 1
  if m - n > limit {
    return beyond
  }
  let mut start = 0
  while start < n && longer[start] == shorter[start] {
    start += 1
  }
  while n > start && longer[m - 1] == shorter[n - 1] {
    m -= 1
    n -= 1
  }
  m -= start
  n -= start
  if n == 0 {
    return m.min(beyond)
  }
  let row = FixedArray::makei(n + 1, j => j.min(beyond))
  for i = 1; i <= m; i = i + 1 {
    let low = (i - limit).max(1)
    let high = n.min(i + limit)
    let mut diagonal = row[low - 1]
    row[low - 1] = if low == 1 { i.min(beyond) } else { beyond }
    let mut best = beyond
    for j = low; j <= high; j = j + 1 {
      let above = row[j]
      let cost = if longer[start + i - 1] == shorter[start + j - 1] {
        0
      } else {
        1
      }
      row[j] = (diagonal + cost).min(1 + above.min(row[j - 1]))
      best = best.min(row[j])
      diagonal = above
    }
    if best > limit {
      return beyond
    }
  }
  row[n].min(beyond)
}

///|
// A closed source can expose a relative order only through two spellings
// with distinct owners in BOTH contracts. If different names witness the
// two differences from the first pair, those names form the pair together.
// Check spellings directly because alias splits need not be confirmed renames.
fn has_order_pair(old : PreparedContract, next : PreparedContract) -> Bool {
  let mut first_old = -1
  let mut first_new = -1
  let mut multiple_old = false
  let mut multiple_new = false
  for name, oi in old.owners {
    guard next.owners.get(name) is Some(ni) else { continue }
    if first_old < 0 {
      first_old = oi
      first_new = ni
    } else {
      multiple_old = multiple_old || oi != first_old
      multiple_new = multiple_new || ni != first_new
      if multiple_old && multiple_new {
        return true
      }
    }
  }
  false
}
