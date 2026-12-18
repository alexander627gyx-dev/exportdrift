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
fn declaration(index : Int32, alias_index : Int32?) -> String {
  match alias_index {
    None => "column \{index + 1}"
    Some(i) => "column \{index + 1}, alias \{i + 1}"
  }
}

///|
fn Contract::register_name(
  self : Contract,
  owners : Map[String, Int32],
  name : String,
  index : Int32,
  alias_index : Int32?,
) -> Unit raise ContractError {
  if is_blank_name(name) {
    raise InvalidContract(
      "column names and aliases must not be blank (\{declaration(index, alias_index)})",
    )
  }
  if name.contains("\u{0000}") {
    raise InvalidContract(
      "column names and aliases must not contain NUL (\{declaration(index, alias_index)})",
    )
  }
  owners.update(name, previous => {
    if previous is Some(first_index) {
      let label = Json(name).stringify()
      // Resolve the original spelling only on error, keeping one integer
      // per entry in the index used by every subsequent check.
      let first = self.columns[first_index]
      let original = if first.name == name {
        None
      } else {
        first.aliases.search(name)
      }
      raise InvalidContract(
        "name or alias is declared more than once: \{label} (\{declaration(index, alias_index)}, first declared in \{declaration(first_index, original)})",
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
/// Return the validated contract snapshot held by this prepared contract.
pub fn PreparedContract::contract(self : PreparedContract) -> Contract {
  self.contract
}

///|
fn hex_u64(value : UInt64) -> String {
  let digits : FixedArray[Char] = [
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
  ]
  let buf = StringBuilder()
  for shift = 60; shift >= 0; shift = shift - 4 {
    let nibble = ((value >> shift) & 0xfUL).to_int()
    buf.write_char(digits[nibble])
  }
  buf.to_string()
}

///|
fn fnv1a_64(text : String, seed : UInt64) -> UInt64 {
  let mut hash = seed
  for ch in text {
    let code = ch.to_int().to_uint64()
    hash = hash ^ (code & 0xffUL)
    hash = hash * 1099511628211UL
    hash = hash ^ ((code >> 8) & 0xffUL)
    hash = hash * 1099511628211UL
    hash = hash ^ ((code >> 16) & 0xffUL)
    hash = hash * 1099511628211UL
  }
  hash
}

///|
/// Compute a deterministic 128-bit hexadecimal fingerprint of a contract's
/// canonical semantic structure (independent of JSON whitespace or formatting).
pub fn Contract::fingerprint(self : Contract) -> String {
  let canonical = self.to_json().stringify()
  let h1 = fnv1a_64(canonical, 14695981039346656037UL)
  let h2 = fnv1a_64("ed:" + canonical, 12638153115695167455UL)
  hex_u64(h1) + hex_u64(h2)
}

///|
/// Return the deterministic fingerprint of the validated contract.
pub fn PreparedContract::fingerprint(self : PreparedContract) -> String {
  self.contract.fingerprint()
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
    self.register_name(owners, column.name, index, None)
    for alias_index, alternate in column.aliases {
      self.register_name(owners, alternate, index, Some(alias_index))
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
/// Duplicate object keys and likely field typos are rejected.
pub fn parse_contract(input : String) -> Contract raise {
  PreparedContract::parse(input).contract
}

///|
/// Decode and validate a JSON contract using explicit strictness options.
pub fn parse_contract_with_options(
  input : String,
  options : ContractParseOptions,
) -> Contract raise {
  PreparedContract::parse_with_options(input, options).contract
}

///|
/// Decode and validate a JSON contract in strict mode, rejecting any unknown
/// fields as well as invisible or edge-whitespace column/alias names.
pub fn parse_contract_strict(input : String) -> Contract raise {
  PreparedContract::parse_strict(input).contract
}

///|
/// Parse and validate once. Reuse the returned index across header checks.
pub fn PreparedContract::parse(input : String) -> PreparedContract raise {
  PreparedContract::parse_with_options(input, ContractParseOptions::default())
}

///|
/// Parse and validate once in strict mode.
pub fn PreparedContract::parse_strict(input : String) -> PreparedContract raise {
  PreparedContract::parse_with_options(input, ContractParseOptions::strict())
}

///|
/// Parse and validate once with explicit contract strictness options.
pub fn PreparedContract::parse_with_options(
  input : String,
  options : ContractParseOptions,
) -> PreparedContract raise {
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
    } else if !exact && value.trunc() == value {
      // A future version need not have any of the version-1 fields.
      // Reject it before attempting to decode that schema.
      raise InvalidContract("only contract version 1 is supported")
    }
  }
  let key_diags : Array[ContractDiagnostic] = []
  inspect_contract_json_keys(json, key_diags)
  for diag in key_diags {
    if options.reject_unknown_fields || diag.code == "contract_field_typo" {
      raise InvalidContract("\{diag.pointer}: \{diag.message}")
    }
  }
  let contract : Contract = @json.from_json(json)
  let prepared = contract.prepare()
  if options.reject_suspicious_names {
    let sem_diags : Array[ContractDiagnostic] = []
    inspect_contract_semantics(contract, sem_diags)
    for diag in sem_diags {
      if diag.blocking_in_strict {
        raise InvalidContract("\{diag.pointer}: \{diag.message}")
      }
    }
  }
  prepared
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
