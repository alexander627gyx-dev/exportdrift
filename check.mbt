///|
#derive(Eq, Debug, ToJson)
pub(all) struct Binding {
  name : String
  observed : String
  index : Int32
}

///|
pub extend Binding with Eq::{equal, not_equal}

///|
pub extend Binding with @debug.Debug::{to_repr}

///|
pub extend Binding with ToJson::{to_json}

///|
#derive(ToJson)
pub(all) struct Issue {
  code : String
  name : String
  indices : Array[Int32]
  blocking : Bool
}

///|
pub extend Issue with ToJson::{to_json}

///|
#derive(ToJson)
pub(all) struct Report {
  compatible : Bool
  mapping : Array[Binding]
  issues : Array[Issue]
}

///|
pub extend Report with ToJson::{to_json}

///|
/// Compare header fields under the contract. Indices are zero-based.
/// Mapping is ordered by canonical schema position and lists only unique matches.
pub fn check_header(
  contract : Contract,
  header : Array[String],
) -> Report raise ContractError {
  contract.prepare().check_header(header)
}

///|
/// Parse the first logical record using the prepared delimiter. A malformed
/// CSV header raises HeaderError. A valid but incompatible one returns a report.
pub fn PreparedContract::check_csv(
  self : PreparedContract,
  csv : String,
) -> Report raise HeaderError {
  self.check_header(parse_header(csv, self.separator()))
}

///|
/// Compare header fields under the contract and an explicit validation policy.
pub fn check_header_with_policy(
  contract : Contract,
  header : Array[String],
  policy : CheckPolicy,
) -> Report raise {
  contract.prepare().check_header_with_policy(header, policy)
}

///|
/// Parse the first logical record using the prepared delimiter and apply the
/// given validation policy.
pub fn PreparedContract::check_csv_with_policy(
  self : PreparedContract,
  csv : String,
  policy : CheckPolicy,
) -> Report raise {
  policy.validate()
  let header = parse_header(csv, self.separator())
  self.check_header_with_policy(header, policy)
}

///|
/// Check one header with explicit strictness, threshold, delimiter-mismatch,
/// and suspicious-name validation rules.
pub fn PreparedContract::check_header_with_policy(
  self : PreparedContract,
  header : Array[String],
  policy : CheckPolicy,
) -> Report raise PolicyError {
  let base = self.check_header_base(header)
  apply_policy_checks(self, header, base, policy)
}

///|
/// Check one header without rebuilding the validated name index.
pub fn PreparedContract::check_header(
  self : PreparedContract,
  header : Array[String],
) -> Report {
  let base = self.check_header_base(header)
  // On non-empty headers with zero matched columns and no other blocking errors
  // (e.g. all-optional contract with allow_extra=true), surface a non-blocking
  // diagnostic while keeping lenient compatibility intact.
  if !header.is_empty() &&
    base.mapping.is_empty() &&
    !base.issues.any(fn(i) { i.blocking }) {
    let issues : Array[Issue] = []
    for i in base.issues {
      issues.push(i)
    }
    issues.push({
      code: "zero_matched_columns",
      name: "",
      indices: [],
      blocking: false,
    })
    return { compatible: base.compatible, mapping: base.mapping, issues, }
  }
  base
}

///|
fn PreparedContract::check_header_base(
  self : PreparedContract,
  header : Array[String],
) -> Report {
  let contract = self.contract
  let owners = self.owners
  let seen : Map[String, Int32] = Map([])
  // Most fields match at most once. Store lists only for ambiguous fields.
  let first_positions = FixedArray::make(contract.columns.length(), -1)
  let ambiguous_positions : Map[Int32, Array[Int32]] = Map([])
  let issues : Array[Issue] = []
  if header.is_empty() {
    issues.push({ code: "empty_header", name: "", indices: [], blocking: true, })
  }
  for index, name in header {
    // Registered names are already validated. A first match for an owner
    // cannot be a duplicate, even when it is an alias.
    let owner = owners.get(name)
    if owner is Some(slot) && first_positions[slot] < 0 {
      first_positions[slot] = index
      continue
    }
    if owner is None && is_blank_name(name) {
      issues.push({
        code: "blank_header",
        name,
        indices: [index],
        blocking: true,
      })
      continue
    }
    if owner is None && name.contains("\u{0000}") {
      issues.push({
        code: "nul_header",
        name,
        indices: [index],
        blocking: true,
      })
      continue
    }
    // Only extras and alternate spellings of an ambiguous field need a
    // separate name table. Keep the first index of each exact spelling.
    let previous = if owner is Some(slot) &&
      header[first_positions[slot]] == name {
      Some(first_positions[slot])
    } else {
      seen.get(name)
    }
    if previous is Some(first_index) {
      issues.push({
        code: "duplicate_header",
        name,
        indices: [first_index, index],
        blocking: true,
      })
    } else {
      seen[name] = index
    }
    match owner {
      Some(slot) =>
        if ambiguous_positions.get(slot) is Some(positions) {
          positions.push(index)
        } else {
          ambiguous_positions[slot] = [first_positions[slot], index]
        }
      None =>
        issues.push({
          code: "extra_column",
          name,
          indices: [index],
          blocking: !contract.allow_extra,
        })
    }
  }
  let mapping : Array[Binding] = []
  let has_ambiguity = !ambiguous_positions.is_empty()
  let reordered : Array[Int32] = []
  let mut highest = -1
  for index, column in contract.columns {
    let observed_index = first_positions[index]
    if observed_index < 0 {
      if column.required {
        issues.push({
          code: "missing_required",
          name: column.name,
          indices: [],
          blocking: true,
        })
      }
      continue
    }
    if has_ambiguity && ambiguous_positions.get(index) is Some(positions) {
      issues.push({
        code: "ambiguous_column",
        name: column.name,
        indices: positions,
        blocking: true,
      })
      continue
    }
    let observed = header[observed_index]
    mapping.push({ name: column.name, observed, index: observed_index, })
    if observed != column.name {
      issues.push({
        code: "alias_used",
        name: column.name,
        indices: [observed_index],
        blocking: false,
      })
    }
    if observed_index < highest {
      reordered.push(observed_index)
    } else {
      highest = observed_index
    }
  }
  if !reordered.is_empty() {
    issues.push({
      code: "order_changed",
      name: "",
      indices: reordered,
      blocking: contract.enforce_order,
    })
  }
  { compatible: !issues.any(fn(issue) { issue.blocking }), mapping, issues, }
}
