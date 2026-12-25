///|
extern "js" fn watch_output_errors() -> Unit =
  #| () => {
  #|   process.stderr.on("error", () => { process.exitCode = 2; });
  #|   process.stdout.on("error", error => {
  #|     process.exitCode = 2;
  #|     process.stderr.write("Cannot write to stdout: " + (error.code || "I/O error") + "\n");
  #|   });
  #| }

///|
extern "js" fn stdout(text : String) -> Unit =
  #| (text) => { process.stdout.write(text + "\n"); }

///|
fn delimiter_named(name : String) -> @drift.Delimiter raise CliError {
  match name {
    "comma" => @drift.Comma
    "semicolon" => @drift.Semicolon
    "tab" => @drift.Tab
    _ => raise CliError("expected comma, semicolon, or tab as delimiter")
  }
}

///|
/// Split `--option=value` into `(option, Some(value))`. Plain tokens stay intact.
fn split_option_token(arg : String) -> (String, String?) {
  if arg.has_prefix("--") {
    match arg.split_once("=") {
      Some((flag, value)) => (flag.to_owned(), Some(value.to_owned()))
      None => (arg, None)
    }
  } else {
    (arg, None)
  }
}

///|
fn require_no_inline_value(
  flag : String,
  inline_val : String?,
) -> Unit raise CliError {
  if inline_val is Some(_) {
    raise CliError("option \{flag} does not accept a value")
  }
}

///|
fn mark_unique_option(
  seen : Map[String, Bool],
  flag : String,
) -> Unit raise CliError {
  if seen.contains(flag) {
    raise CliError("duplicate option: \{flag}")
  }
  seen[flag] = true
}

///|
/// Read a required non-empty option value.
/// - With `--opt=value`, hyphen-prefixed values (e.g. `--name=-*.csv`) are allowed.
/// - With `--opt <value>`, subsequent option-like tokens starting with `-` are rejected
///   so missing values never silently swallow later flags such as `--strict`.
fn take_option_value(
  args : ArrayView[String],
  i : Int32,
  flag : String,
  inline_val : String?,
) -> (String, Int32) raise CliError {
  match inline_val {
    Some(val) => {
      if val.is_empty() {
        raise CliError("empty value for \{flag}")
      }
      (val, i + 1)
    }
    None => {
      guard i + 1 < args.length() else {
        raise CliError("missing value for \{flag}")
      }
      let next = args[i + 1]
      if next.is_empty() {
        raise CliError("empty value for \{flag}")
      }
      if next.has_prefix("-") {
        // An invalid default or the next inline assignment may contain row data.
        if flag == "--default" || next.has_prefix("--default=") {
          raise CliError(
            "missing value for \{flag} (use \{flag}=<value> for a value starting with a hyphen)",
          )
        }
        raise CliError(
          "missing value for \{flag} (got option-like token \{Json(next).stringify()}; use \{flag}=\{next} if this value is intentional)",
        )
      }
      (next, i + 2)
    }
  }
}

///|
fn require_non_empty_positional(
  value : String,
  label : String,
) -> Unit raise CliError {
  if value.is_empty() {
    raise CliError("invalid \{label}: must not be empty")
  }
}

///|
fn is_blank_text(s : String) -> Bool {
  s.all(Char::is_whitespace)
}

///|
fn cli_lex_compare(a : String, b : String) -> Int32 {
  let sa = a.to_array()
  let sb = b.to_array()
  let limit = if sa.length() < sb.length() { sa.length() } else { sb.length() }
  for i = 0; i < limit; i = i + 1 {
    if sa[i] < sb[i] {
      return -1
    }
    if sa[i] > sb[i] {
      return 1
    }
  }
  if sa.length() < sb.length() {
    -1
  } else if sa.length() > sb.length() {
    1
  } else {
    0
  }
}

///|
priv struct PolicyBuilder {
  mut strict : Bool
  mut reject_unknown_fields : Bool
  mut zero_override : Bool?
  mut min_matched : Int32?
  mut min_ratio : Double?
}

///|
fn PolicyBuilder::new() -> PolicyBuilder {
  {
    strict: false,
    reject_unknown_fields: false,
    zero_override: None,
    min_matched: None,
    min_ratio: None,
  }
}

///|
fn parse_non_negative_int(raw : String, flag : String) -> Int32 raise CliError {
  if raw.is_empty() {
    raise CliError("invalid \{flag} value: expected non-negative integer")
  }
  let mut value : Int32 = 0
  for ch in raw {
    if ch < '0' || ch > '9' {
      raise CliError(
        "invalid \{flag} value \{Json(raw).stringify()}: expected non-negative integer",
      )
    }
    let digit = ch.to_int() - '0'.to_int()
    if value > 214748364 || (value == 214748364 && digit > 7) {
      raise CliError("invalid \{flag} value: integer overflow")
    }
    value = value * 10 + digit
  }
  value
}

///|
fn parse_ratio(raw : String, flag : String) -> Double raise CliError {
  @drift.CheckPolicy::parse_match_ratio(raw) catch {
    @drift.InvalidPolicy(reason) =>
      raise CliError(
        "invalid \{flag} value \{Json(raw).stringify()}: \{reason}",
      )
  }
}

///|
/// Try to consume a shared policy CLI flag at index `i`. Enforces uniqueness,
/// mutual-exclusion (`--no-zero-matches` vs `--allow-zero-matches`), and strict
/// value reading (supporting `--opt=val` while preventing missing values from
/// swallowing subsequent flags).
fn PolicyBuilder::try_consume(
  self : PolicyBuilder,
  args : ArrayView[String],
  i : Int32,
  seen : Map[String, Bool],
) -> Int32? raise CliError {
  let (flag, inline_val) = split_option_token(args[i])
  match flag {
    "--strict" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      self.strict = true
      self.reject_unknown_fields = true
      Some(i + 1)
    }
    "--reject-unknown-fields" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      self.reject_unknown_fields = true
      Some(i + 1)
    }
    "--no-zero-matches" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      if seen.contains("--allow-zero-matches") {
        raise CliError(
          "conflicting options: --no-zero-matches and --allow-zero-matches cannot be used together",
        )
      }
      self.zero_override = Some(false)
      Some(i + 1)
    }
    "--allow-zero-matches" => {
      require_no_inline_value(flag, inline_val)
      mark_unique_option(seen, flag)
      if seen.contains("--no-zero-matches") {
        raise CliError(
          "conflicting options: --no-zero-matches and --allow-zero-matches cannot be used together",
        )
      }
      self.zero_override = Some(true)
      Some(i + 1)
    }
    "--min-matched" => {
      mark_unique_option(seen, flag)
      let (raw, next_i) = take_option_value(args, i, flag, inline_val)
      self.min_matched = Some(parse_non_negative_int(raw, flag))
      Some(next_i)
    }
    "--min-match-ratio" => {
      mark_unique_option(seen, flag)
      let (raw, next_i) = take_option_value(args, i, flag, inline_val)
      self.min_ratio = Some(parse_ratio(raw, flag))
      Some(next_i)
    }
    _ => None
  }
}

///|
fn PolicyBuilder::build_with_base(
  self : PolicyBuilder,
  lenient_base : @drift.CheckPolicy,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  let parse_opts : @drift.ContractParseOptions = {
    reject_unknown_fields: self.reject_unknown_fields,
    reject_suspicious_names: self.strict,
  }
  let base = if self.strict {
    @drift.CheckPolicy::strict()
  } else {
    lenient_base
  }
  let allow_zero = match self.zero_override {
    Some(v) => v
    None => base.allow_zero_matches
  }
  let policy : @drift.CheckPolicy = {
    ..base,
    allow_zero_matches: allow_zero,
    min_matched_columns: self.min_matched,
    min_match_ratio: self.min_ratio,
  }
  policy.validate() catch {
    @drift.InvalidPolicy(msg) => raise CliError(msg)
  }
  (parse_opts, policy)
}

///|
fn PolicyBuilder::build(
  self : PolicyBuilder,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  self.build_with_base(@drift.CheckPolicy::default())
}

///|
fn PolicyBuilder::build_for_normalize(
  self : PolicyBuilder,
) -> (@drift.ContractParseOptions, @drift.CheckPolicy) raise CliError {
  self.build_with_base(@drift.CheckPolicy::normalize_default())
}

///|
fn path_for_text(path : String) -> String {
  if path.any(ch => ch.to_int() < 0x20) {
    Json(path).stringify()
  } else {
    path
  }
}
