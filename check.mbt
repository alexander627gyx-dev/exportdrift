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
/// Check one header without rebuilding the validated name index.
pub fn PreparedContract::check_header(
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
    if is_blank_name(name) {
      issues.push({
        code: "blank_header",
        name,
        indices: [index],
        blocking: true,
      })
      continue
    }
    if name.contains("\u{0000}") {
      issues.push({
        code: "nul_header",
        name,
        indices: [index],
        blocking: true,
      })
      continue
    }
    if seen.get(name) is Some(previous) {
      issues.push({
        code: "duplicate_header",
        name,
        indices: [previous, index],
        blocking: true,
      })
    } else {
      seen[name] = index
    }
    match owners.get(name) {
      Some(owner) => {
        let first = first_positions[owner]
        if first < 0 {
          first_positions[owner] = index
        } else if ambiguous_positions.get(owner) is Some(positions) {
          positions.push(index)
        } else {
          ambiguous_positions[owner] = [first, index]
        }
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
