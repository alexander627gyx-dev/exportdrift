///|
#derive(ToJson)
pub(all) struct BindingChange {
  code : String
  name : String
  before_index : Int32?
  after_index : Int32?
  before : Json
  after : Json
  breaks_backward : Bool
  breaks_forward : Bool
}

///|
pub extend BindingChange with ToJson::{to_json}

///|
#derive(ToJson)
pub(all) struct BindingDiff {
  backward_compatible : Bool
  forward_compatible : Bool
  changes : Array[BindingChange]
}

///|
pub extend BindingDiff with ToJson::{to_json}

///|
// Alias matches do not preserve a canonical binding if the owner changes.
fn PreparedContract::declares(
  self : PreparedContract,
  name : String,
  owner : String,
) -> Bool {
  self.owners.get(name) is Some(i) && self.contract.columns[i].name == owner
}

///|
fn PreparedContract::canonical_index(
  self : PreparedContract,
  name : String,
) -> Int32? {
  if self.owners.get(name) is Some(i) && self.contract.columns[i].name == name {
    Some(i)
  } else {
    None
  }
}

///|
// An old extra may now compete with a second spelling or occur out of order.
fn addition_breaks(
  source : Contract,
  target : Contract,
  column : Column,
) -> Bool {
  column.required ||
  (
    source.allow_extra &&
    (
      !column.aliases.is_empty() ||
      (target.enforce_order && target.columns.length() > 1)
    )
  )
}

///|
/// Compare version-1 contracts. Backward compatibility preserves every
/// accepted old header and all its canonical bindings under the new contract.
/// Forward compatibility applies the same rule in the opposite direction.
pub fn PreparedContract::diff(
  self : PreparedContract,
  newer : PreparedContract,
) -> BindingDiff {
  let old = self.contract
  let next = newer.contract
  let changes : Array[BindingChange] = []
  let change = (code, name, before, after, breaks_backward, breaks_forward) => {
    changes.push({
      code,
      name,
      before,
      after,
      before_index: self.canonical_index(name),
      after_index: newer.canonical_index(name),
      breaks_backward,
      breaks_forward,
    })
  }
  if old.delimiter != next.delimiter {
    change(
      "delimiter",
      "",
      ToJson::to_json(old.delimiter),
      ToJson::to_json(next.delimiter),
      true,
      true,
    )
  }
  if old.allow_extra != next.allow_extra {
    change(
      "allow_extra",
      "",
      ToJson::to_json(old.allow_extra),
      ToJson::to_json(next.allow_extra),
      old.allow_extra,
      next.allow_extra,
    )
  }
  let retained = []
  for col in old.columns {
    let name = col.name
    guard newer.canonical_index(name) is Some(index) else {
      change(
        "column_removed",
        name,
        ToJson::to_json(col),
        Json::null(),
        true,
        addition_breaks(next, old, col),
      )
      continue
    }
    retained.push(name)
    let updated = next.columns[index]
    if col.required != updated.required {
      // An accepted nonempty header of a closed one-column contract
      // necessarily includes its only column, even when marked optional.
      change(
        "required",
        name,
        ToJson::to_json(col.required),
        ToJson::to_json(updated.required),
        updated.required && old.can_omit_column(),
        col.required && next.can_omit_column(),
      )
    }
    for alternate in col.aliases {
      if !newer.declares(alternate, name) {
        change(
          "alias_removed",
          name,
          ToJson::to_json(alternate),
          Json::null(),
          true,
          next.allow_extra,
        )
      }
    }
    for alternate in updated.aliases {
      if !self.declares(alternate, name) {
        change(
          "alias_added",
          name,
          Json::null(),
          ToJson::to_json(alternate),
          old.allow_extra,
          true,
        )
      }
    }
  }
  let reordered = []
  for col in next.columns {
    if self.declares(col.name, col.name) {
      reordered.push(col.name)
    } else {
      change(
        "column_added",
        col.name,
        Json::null(),
        ToJson::to_json(col),
        addition_breaks(old, next, col),
        true,
      )
    }
  }
  if old.enforce_order != next.enforce_order {
    change(
      "enforce_order",
      "",
      ToJson::to_json(old.enforce_order),
      ToJson::to_json(next.enforce_order),
      next.enforce_order && retained.length() > 1,
      old.enforce_order && retained.length() > 1,
    )
  }
  if retained != reordered {
    change(
      "column_order",
      "",
      ToJson::to_json(retained),
      ToJson::to_json(reordered),
      next.enforce_order,
      old.enforce_order,
    )
  }
  {
    backward_compatible: !changes.any(c => c.breaks_backward),
    forward_compatible: !changes.any(c => c.breaks_forward),
    changes,
  }
}

///|
// A nonempty header can omit a declared field only if another name is valid.
fn Contract::can_omit_column(self : Contract) -> Bool {
  self.allow_extra || self.columns.length() > 1
}
