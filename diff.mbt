///|
/// Compatibility evaluation direction when comparing an old contract with a new one.
/// - `ExistingExports`: checks whether CSV files valid under the old contract
///   remain accepted by the new contract (backward compatibility for existing producers).
/// - `DownstreamConsumer`: checks whether CSV files valid under the new contract
///   remain accepted by a consumer still validating against the old contract.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum CompatibilityDirection {
  ExistingExports
  DownstreamConsumer
}

///|
pub extend CompatibilityDirection with Eq::{equal, not_equal}

///|
pub extend CompatibilityDirection with @debug.Debug::{to_repr}

///|
pub extend CompatibilityDirection with ToJson::{to_json}

///|
pub extend CompatibilityDirection with @json.FromJson::{from_json}

///|
pub fn CompatibilityDirection::label(self : CompatibilityDirection) -> String {
  match self {
    ExistingExports => "existing_exports"
    DownstreamConsumer => "downstream_consumer"
  }
}

///|
/// Severity / compatibility classification for a contract change.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ChangeImpact {
  Compatible
  ManualReview
  Breaking
}

///|
pub extend ChangeImpact with Eq::{equal, not_equal}

///|
pub extend ChangeImpact with @debug.Debug::{to_repr}

///|
pub extend ChangeImpact with ToJson::{to_json}

///|
pub extend ChangeImpact with @json.FromJson::{from_json}

///|
pub fn ChangeImpact::label(self : ChangeImpact) -> String {
  match self {
    Compatible => "compatible"
    ManualReview => "manual_review"
    Breaking => "breaking"
  }
}

///|
/// Structured category of a detected difference between two contracts.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ChangeKind {
  DelimiterChanged
  AllowExtraChanged
  EnforceOrderChanged
  FieldAdded
  FieldRemoved
  FieldRenamed
  RenameCandidate
  FieldOrderChanged
  RequiredChanged
  AliasAdded
  AliasRemoved
  AliasReassigned
}

///|
pub extend ChangeKind with Eq::{equal, not_equal}

///|
pub extend ChangeKind with @debug.Debug::{to_repr}

///|
pub extend ChangeKind with ToJson::{to_json}

///|
pub extend ChangeKind with @json.FromJson::{from_json}

///|
pub fn ChangeKind::label(self : ChangeKind) -> String {
  match self {
    DelimiterChanged => "delimiter_changed"
    AllowExtraChanged => "allow_extra_changed"
    EnforceOrderChanged => "enforce_order_changed"
    FieldAdded => "field_added"
    FieldRemoved => "field_removed"
    FieldRenamed => "field_renamed"
    RenameCandidate => "rename_candidate"
    FieldOrderChanged => "field_order_changed"
    RequiredChanged => "required_changed"
    AliasAdded => "alias_added"
    AliasRemoved => "alias_removed"
    AliasReassigned => "alias_reassigned"
  }
}

///|
/// One structured change item with impact classification, reason, and migration guidance.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContractChange {
  kind : ChangeKind
  impact : ChangeImpact
  fields : Array[String]
  detail : String
  migration : String
  old_value : String?
  new_value : String?
}

///|
pub extend ContractChange with Eq::{equal, not_equal}

///|
pub extend ContractChange with @debug.Debug::{to_repr}

///|
pub extend ContractChange with ToJson::{to_json}

///|
pub extend ContractChange with @json.FromJson::{from_json}

///|
/// Summary counts and overall verdict for a contract diff.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct DiffSummary {
  direction : CompatibilityDirection
  overall_impact : ChangeImpact
  breaking : Int32
  manual_review : Int32
  compatible : Int32
  total_changes : Int32
}

///|
pub extend DiffSummary with Eq::{equal, not_equal}

///|
pub extend DiffSummary with @debug.Debug::{to_repr}

///|
pub extend DiffSummary with ToJson::{to_json}

///|
pub extend DiffSummary with @json.FromJson::{from_json}

///|
/// Complete deterministic diff between two validated contracts.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContractDiff {
  summary : DiffSummary
  changes : Array[ContractChange]
}

///|
pub extend ContractDiff with Eq::{equal, not_equal}

///|
pub extend ContractDiff with @debug.Debug::{to_repr}

///|
pub extend ContractDiff with ToJson::{to_json}

///|
pub extend ContractDiff with @json.FromJson::{from_json}

///|
pub fn ContractDiff::is_breaking(self : ContractDiff) -> Bool {
  self.summary.breaking > 0
}

///|
pub fn ContractDiff::needs_review(self : ContractDiff) -> Bool {
  self.summary.manual_review > 0
}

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
fn levenshtein_distance(a : String, b : String) -> Int32 {
  let sa = a.to_array()
  let sb = b.to_array()
  let m = sa.length()
  let n = sb.length()
  if m == 0 {
    return n
  }
  if n == 0 {
    return m
  }
  let mut prev = FixedArray::makei(n + 1, j => j)
  for i = 1; i <= m; i = i + 1 {
    let curr = FixedArray::make(n + 1, 0)
    curr[0] = i
    for j = 1; j <= n; j = j + 1 {
      let cost = if sa[i - 1] == sb[j - 1] { 0 } else { 1 }
      let del = prev[j] + 1
      let ins = curr[j - 1] + 1
      let sub = prev[j - 1] + cost
      let mut best = del
      if ins < best {
        best = ins
      }
      if sub < best {
        best = sub
      }
      curr[j] = best
    }
    prev = curr
  }
  prev[n]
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
fn shared_names(a : Column, b : Column) -> Array[String] {
  let a_names = column_all_names(a)
  let b_names = column_all_names(b)
  let common : Array[String] = []
  for name in a_names {
    if b_names.contains(name) {
      common.push(name)
    }
  }
  common
}

///|
fn rename_candidate_reason(
  old_idx : Int32,
  old_col : Column,
  new_idx : Int32,
  new_col : Column,
  single_swap : Bool,
) -> String? {
  let na = normalize_identifier(old_col.name)
  let nb = normalize_identifier(new_col.name)
  if !na.is_empty() && na == nb {
    return Some("normalized column names match (\{na})")
  }
  let max_len = if na.length() > nb.length() {
    na.length()
  } else {
    nb.length()
  }
  if max_len >= 4 {
    let dist = levenshtein_distance(na, nb)
    if dist <= 2 || dist * 3 <= max_len {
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
  let new_by_name : Map[String, Int32] = Map([])
  for ni, col in new_contract.columns {
    new_by_name[col.name] = ni
  }
  for oi, col in old_contract.columns {
    if new_by_name.get(col.name) is Some(ni) {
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
  let unmatched_new : Array[Int32] = []
  for ni = 0; ni < new_count; ni = ni + 1 {
    if new_to_old[ni] < 0 {
      unmatched_new.push(ni)
    }
  }

  // Build bipartite overlap graph between unmatched old/new columns via explicit
  // canonical/alias overlap. Only unique 1-to-1 links qualify as confirmed renames.
  let old_links : Map[Int32, Array[Int32]] = Map([])
  let new_links : Map[Int32, Array[Int32]] = Map([])
  for oi in unmatched_old {
    for ni in unmatched_new {
      let overlap = shared_names(
        old_contract.columns[oi],
        new_contract.columns[ni],
      )
      if !overlap.is_empty() {
        match old_links.get(oi) {
          Some(list) => list.push(ni)
          None => old_links[oi] = [ni]
        }
        match new_links.get(ni) {
          Some(list) => list.push(oi)
          None => new_links[ni] = [oi]
        }
      }
    }
  }

  let confirmed_renames : Array[(Int32, Int32)] = []
  for oi in unmatched_old {
    if old_links.get(oi) is Some(targets) && targets.length() == 1 {
      let ni = targets[0]
      if new_links.get(ni) is Some(sources) && sources.length() == 1 {
        old_to_new[oi] = ni
        new_to_old[ni] = oi
        confirmed_renames.push((oi, ni))
      }
    }
  }

  // 3. Emit confirmed renames (in old contract order).
  for pair in confirmed_renames {
    let (oi, ni) = pair
    let old_col = old_contract.columns[oi]
    let new_col = new_contract.columns[ni]
    let old_preserved = new_col.aliases.contains(old_col.name)
    let new_known_to_old = old_col.aliases.contains(new_col.name)
    let overlap = shared_names(old_col, new_col)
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
  for oi in remaining_removed {
    let old_col = old_contract.columns[oi]
    for ni in remaining_added {
      let new_col = new_contract.columns[ni]
      // Also flag ambiguous multi-way alias overlaps as candidates needing manual review.
      let overlap = shared_names(old_col, new_col)
      let reason = if !overlap.is_empty() {
        Some(
          "ambiguous shared alias/name overlap (" +
          overlap.join(", ") +
          ") across multiple columns",
        )
      } else {
        rename_candidate_reason(oi, old_col, ni, new_col, single_swap)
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
      if !old_col.aliases.contains(alias_name) && alias_name != old_col.name {
        // Check if this alias previously belonged to a DIFFERENT column (reassignment).
        if old_prep.owners.get(alias_name) is Some(prev_oi) && prev_oi != oi {
          continue
        }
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
      if !new_col.aliases.contains(alias_name) && alias_name != new_col.name {
        if new_prep.owners.get(alias_name) is Some(next_ni) && next_ni != ni {
          continue
        }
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
  let matched_new_positions : Array[(String, Int32, Int32)] = []
  for oi = 0; oi < old_count; oi = oi + 1 {
    let ni = old_to_new[oi]
    if ni >= 0 {
      matched_new_positions.push((new_contract.columns[ni].name, oi, ni))
    }
  }
  let mut max_new_idx = -1
  let reordered_fields : Array[String] = []
  for item in matched_new_positions {
    let (name, _, ni) = item
    if ni < max_new_idx {
      reordered_fields.push(name)
    } else {
      max_new_idx = ni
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
    let old_order = matched_new_positions.map(fn(x) { x.0 }).join(", ")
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
      old_value: Some(old_order),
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
/// Render a deterministic human-readable contract diff report.
pub fn ContractDiff::format_text(self : ContractDiff) -> String {
  let s = self.summary
  let buf = StringBuilder()
  let headline = match s.overall_impact {
    Compatible => "Contract diff: COMPATIBLE"
    ManualReview => "Contract diff: MANUAL REVIEW REQUIRED"
    Breaking => "Contract diff: BREAKING"
  }
  buf.write_string("\{headline} (direction: \{s.direction.label()})\n")
  buf.write_string(
    "Summary: total=\{s.total_changes}, breaking=\{s.breaking}, manual_review=\{s.manual_review}, compatible=\{s.compatible}",
  )
  for change in self.changes {
    let tag = match change.impact {
      Breaking => "BREAKING"
      ManualReview => "REVIEW"
      Compatible => "COMPATIBLE"
    }
    buf.write_string("\n- [\{tag}][\{change.kind.label()}] \{change.detail}")
    if !change.fields.is_empty() {
      buf.write_string("\n  fields: " + change.fields.join(", "))
    }
    buf.write_string("\n  migration: \{change.migration}")
  }
  buf.to_string()
}
