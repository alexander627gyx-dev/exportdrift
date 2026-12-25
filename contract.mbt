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
/// Return an independent snapshot. Both arrays are mutable in the public API.
pub fn PreparedContract::contract(self : PreparedContract) -> Contract {
  {
    ..self.contract,
    columns: self.contract.columns.map(col => {
      ..col,
      aliases: col.aliases.copy(),
    }),
  }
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
  let json = decode_contract_document(input)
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

///|
// Compare a lexed JSON number to a non-negative integer without rounding.
// Compare decimal point positions first, then the significant digits padded
// with zeros. No expanded decimal string is needed for large exponents.
fn compare_json_uint(number : String, expected : Int32) -> Int32 {
  let target = expected.to_string()
  if number == target {
    return 0
  }
  let (mantissa, exponent) = match number.find_by(ch => ch is ('e' | 'E')) {
    Some(i) => (number[:i], number[i + 1:])
    None => (number[:], ""[:])
  }
  let mut point = -1
  let mut digits = 0
  let mut leading = 0
  let mut cmp = 0
  for ch in mantissa {
    if ch == '-' {
      continue
    }
    if ch == '.' {
      point = digits
      continue
    }
    if ch == '0' && digits == leading {
      leading += 1
    } else if cmp == 0 {
      let index = digits - leading
      let other = if index < target.length() {
        target[index].to_int()
      } else {
        '0'.to_int()
      }
      cmp = ch.to_int() - other
    }
    digits += 1
  }
  if digits == leading {
    return if expected == 0 { 0 } else { -1 }
  }
  if number.has_prefix("-") {
    return -1
  }
  if expected == 0 {
    return 1
  }
  if point < 0 {
    point = digits
  }
  let mut shift : Int64 = 0
  for ch in exponent {
    if ch is ('-' | '+') {
      continue
    }
    shift = shift * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    // Larger shifts dominate any representable string length.
    if shift > 2147483647L {
      break
    }
  }
  if exponent.has_prefix("-") {
    shift = -shift
  }
  let width = (point - leading).to_int64() + shift
  if width != target.length().to_int64() {
    return if width < target.length().to_int64() { -1 } else { 1 }
  }
  if cmp == 0 &&
    digits - leading < target.length() &&
    target[digits - leading:].any(ch => ch != '0') {
    return -1
  }
  cmp
}

///|
// Audit and parse must agree on the version before interpreting v1 fields.
fn decode_contract_document(input : String) -> Json raise {
  let content = if input.has_prefix("\u{feff}") { input[1:] } else { input[:] }
  let json = @json.parse(
    content,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  // Rounding or exponent clamping can change the value in either direction.
  if json is Object(fields) &&
    fields.get("version") is Some(Number(value, repr=Some(number))) {
    let exact = compare_json_uint(number, 1) == 0
    if exact && value != 1.0 {
      fields["version"] = Json(1)
    } else if !exact && value.trunc() == value {
      // A future version need not have any of the version-1 fields.
      // Reject it before attempting to decode that schema.
      raise InvalidContract("only contract version 1 is supported")
    }
  }
  json
}
