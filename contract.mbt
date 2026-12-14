///|
/// One canonical column, with explicitly permitted names used by exporters.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Column {
  name : String
  aliases : Array[String]
  required : Bool
}

///|
pub extend Column with Eq::{equal, not_equal}

///|
pub extend Column with @debug.Debug::{to_repr}

///|
pub extend Column with ToJson::{to_json}

///|
pub extend Column with @json.FromJson::{from_json}

///|
/// JSON schema version 1. Delimiters are "comma", "semicolon", and "tab".
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct Contract {
  version : Int32
  delimiter : String
  columns : Array[Column]
  allow_extra : Bool
  enforce_order : Bool
}

///|
pub extend Contract with Eq::{equal, not_equal}

///|
pub extend Contract with @debug.Debug::{to_repr}

///|
pub extend Contract with ToJson::{to_json}

///|
pub extend Contract with @json.FromJson::{from_json}

///|
pub suberror ContractError {
  InvalidContract(String)
}

///|
pub fn Contract::separator(self : Contract) -> Delimiter raise ContractError {
  match self.delimiter {
    "comma" => Comma
    "semicolon" => Semicolon
    "tab" => Tab
    value =>
      raise InvalidContract("unsupported delimiter: \{Json(value).stringify()}")
  }
}

///|
// String::trim() only covers a subset of Unicode whitespace.
fn is_blank_name(name : String) -> Bool {
  name.all(Char::is_whitespace)
}

///|
fn register_name(
  owners : Map[String, Int32],
  name : String,
  index : Int32,
) -> Unit raise ContractError {
  if is_blank_name(name) {
    raise InvalidContract(
      "column names and aliases must not be blank (column \{index + 1})",
    )
  }
  if name.contains("\u{0000}") {
    raise InvalidContract(
      "column names and aliases must not contain NUL (column \{index + 1})",
    )
  }
  owners.update(name, previous => {
    if previous is Some(first_index) {
      let label = Json(name).stringify()
      raise InvalidContract(
        "name or alias is declared more than once: \{label} (column \{index + 1}, first declared in column \{first_index + 1})",
      )
    }
    Some(index)
  })
}

///|
/// A validated contract and its name index for checking multiple exports.
/// The parsed columns stay private so the index cannot become stale.
struct PreparedContract {
  contract : Contract
  delimiter : Delimiter
  owners : Map[String, Int32]
}

///|
pub fn PreparedContract::separator(self : PreparedContract) -> Delimiter {
  self.delimiter
}

///|
fn Contract::prepare(self : Contract) -> PreparedContract raise ContractError {
  if self.version != 1 {
    raise InvalidContract("only contract version 1 is supported")
  }
  let delimiter = self.separator()
  if self.columns.is_empty() {
    raise InvalidContract("a contract must declare at least one column")
  }
  let owners : Map[String, Int32] = Map([], capacity=self.columns.length())
  for index, column in self.columns {
    register_name(owners, column.name, index)
    for alternate in column.aliases {
      register_name(owners, alternate, index)
    }
  }
  { contract: self, delimiter, owners, }
}

///|
pub fn Contract::validate(self : Contract) -> Unit raise ContractError {
  ignore(self.prepare())
}

///|
// The JSON lexer has checked the grammar. A value of exactly one has just
// one nonzero digit and the exponent shifts it to the units place.
fn version_is_one(number : String) -> Bool {
  if number == "1" {
    return true
  }
  let (mantissa, exponent) = match number.find_by(ch => ch is ('e' | 'E')) {
    Some(i) => (number[:i], number[i + 1:])
    None => (number[:], ""[:])
  }
  let mut digits = 0
  let mut point = -1
  let mut one = -1
  for ch in mantissa {
    match ch {
      '.' => point = digits
      '0' => digits += 1
      '1' if one < 0 => {
        digits += 1
        one = digits
      }
      _ => return false
    }
  }
  guard one >= 0 else { return false }
  let shift = one - (if point < 0 { digits } else { point })
  // Compare decimal text so even very long exponents cannot overflow.
  let magnitude = exponent.trim_start(chars="+-0")
  if shift == 0 {
    magnitude.is_empty()
  } else {
    exponent.has_prefix("-") == (shift < 0) &&
    magnitude == shift.abs().to_string()[:]
  }
}

///|
/// Decode and validate a JSON contract with an optional leading BOM.
/// Duplicate object keys are rejected.
pub fn parse_contract(input : String) -> Contract raise {
  PreparedContract::parse(input).contract
}

///|
/// Parse and validate once. Reuse the returned index across header checks.
pub fn PreparedContract::parse(input : String) -> PreparedContract raise {
  let content = if input.has_prefix("\u{feff}") { input[1:] } else { input[:] }
  let json = @json.parse(
    content,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  // Rounding or exponent clamping can change the value in either direction.
  if json is Object(fields) &&
    fields.get("version") is Some(Number(value, repr=Some(number))) {
    let exact = version_is_one(number)
    if exact && value != 1.0 {
      fields["version"] = Json(1)
    } else if !exact && value == 1.0 {
      raise InvalidContract("only contract version 1 is supported")
    }
  }
  let contract : Contract = @json.from_json(json)
  contract.prepare()
}

///|
/// Build a strict baseline from a trusted sample header.
pub fn snapshot_header(
  header : Array[String],
  delimiter : Delimiter,
) -> Contract raise ContractError {
  let columns = header.map(fn(name) { { name, aliases: [], required: true, } })
  let delimiter = match delimiter {
    Comma => "comma"
    Semicolon => "semicolon"
    Tab => "tab"
  }
  let contract = {
    version: 1,
    delimiter,
    columns,
    allow_extra: false,
    enforce_order: true,
  }
  contract.validate()
  contract
}
