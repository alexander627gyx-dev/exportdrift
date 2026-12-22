///|
test "usage, help, missing files and invalid separators" {
  let help = command(["--help"], 0)
  assert_true(help.stdout.contains("Usage:"))
  assert_eq(command(["-h"], 0).stdout, help.stdout)
  let bad = command(["check", "--json"], 2)
  assert_eq(bad.stderr, "Invalid arguments.\n" + help.stdout)
  let missing = invalid_csv("examples/does-not-exist.csv")
  assert_true(missing.contains("ENOENT") || missing.contains("no such file"))
  ignore(invalid_csv("missing\nfixture.csv"))
  let separator = command(["snapshot", baseline, "pipe"], 2)
  assert_true(separator.stderr.contains("comma, semicolon, or tab"))
  let example = snapshot(baseline)
  assert_eq(example.version, 1)
  assert_true(example.enforce_order)
  assert_false(example.allow_extra)
  assert_eq(example.columns.map(c => c.name), [
    "transaction_id", "amount", "settled_at", "note",
  ])
}

///|
test "payment fixtures map renamed fields and block competing aliases" {
  let good = check_json(payments, "examples/payments-renamed.csv", 0)
  assert_eq(good.mapping, [
    { name: "transaction_id", observed: "交易编号", index: 1, },
    { name: "amount", observed: "Amount, CNY", index: 0, },
    { name: "settled_at", observed: "入账日期", index: 2, },
  ])
  assert_eq(good.issues.map(i => i.code), [
    "extra_column", "alias_used", "alias_used", "alias_used", "order_changed",
  ])
  let csv = "examples/payments-broken.csv"
  let bad = check_json(payments, csv, 1)
  assert_eq(bad.issues.map(i => i.code), [
    "ambiguous_column", "missing_required",
  ])
  assert_eq(bad.issues[0].indices, [0, 1])
  let human = command(["check", payments, csv], 1).stdout
  assert_true(human.has_prefix("Incompatible header\n"))
  assert_true(human.contains("missing required column \"amount\""))
}

///|
test "16,000 columns survive snapshot, JSON mapping and terminal batching" {
  let names = Array::makei(16000, i => i.to_string(radix=36).pad_start(3, '0'))
  let csv = fixture("wide.csv", names.join(",") + "\n")
  let contract = fixture("wide.json", command(["snapshot", csv], 0).stdout)
  let report = check_json(contract, csv, 0)
  assert_eq(report.mapping.length(), names.length())
  assert_true(report.issues.is_empty())
  for index, column in report.mapping {
    assert_eq(column.index, index)
    assert_eq(column.observed, names[index])
    assert_eq(column.name, names[index])
  }
  let lines = command(["check", payments, csv], 1).stdout.split("\n").to_array()
  assert_eq(lines[0], "Incompatible header")
  for position in [1, 255, 256, 257, names.length()] {
    let label = Json(names[position - 1]).stringify()
    assert_eq(
      lines[position].to_owned(),
      "INFO [extra_column] unexpected name \{label} at input column [\{position}]",
    )
  }
  assert_true(lines[lines.length() - 1].is_empty())
}

///|
test "invalid encoding takes precedence over quote errors at read and size boundaries" {
  let cases : Array[(String, Bytes)] = [
    ("", b"\xff\n"),
    ("\"金额\"", b"\xff\n"),
    ("\"金额\"", b"\xe2\x28\xa1\n"),
    ("\"金额\"", b"\xf0\x9f"),
    ("\"金额", b"\xff\n"),
    ("\"a\n" + "x".repeat(4090) + "\"", b"\xf0\x9f"),
    ("\"" + "x".repeat(65532) + "\"", b"\xf0\x28\x80\x80"),
    ("\"" + "x".repeat(65532) + "\"", b"\xf0\x9f\n"),
    ("\"" + "x".repeat(65533) + "\"", b"\xe2\r\n"),
  ]
  for index, pair in cases {
    let (prefix, tail) = pair
    let path = temporary_file(
      "encoding-\{index}.csv",
      @utf8.encode(prefix) + tail,
    )
    assert_eq(invalid_csv(path), "invalid UTF-8")
  }
}

///|
test "diagnostics count Unicode scalars and escape quoted line breaks" {
  for
    index, pair in [
      ("交易🧾\"编号\n", "unexpected quote at position 4"),
      (
        "\u{feff}\"金额\"🧾\n", "unexpected text after a closing quote at position 5",
      ),
      ("\"" + "x".repeat(65532) + "\"🧾\n", "closing quote at position 65535"),
      ("中🧾\u{0}文\n", "NUL in the CSV header at position 3"),
      ("id,,amount\n", "must not be blank (column 2)"),
      ("id,\u{3000}\u{a0}\n", "must not be blank (column 2)"),
      (
        "\"first\nsecond\",\"first\nsecond\"\n", "\"first\\nsecond\" (column 2, first declared in column 1)",
      ),
      ("\"open", "unclosed quote"),
      ("\r\nid", "empty"),
    ] {
    let (csv, expected) = pair
    let detail = invalid_csv(fixture("bad-\{index}.csv", csv))
    assert_true(detail.contains(expected), msg=detail)
  }
}

///|
test "incremental reads preserve embedded BOMs and diagnose errors after quoted newlines" {
  // Exactly 4096 bytes through the first LF, including the file BOM.
  let prefix = "\u{feff}\"" + "x".repeat(4091) + "\n"
  assert_eq(@utf8.encode(prefix).length(), 4096)
  let field = "\u{feff}🧾\r\n尾"
  let good = fixture("continued.csv", prefix + field + "\",id\r\n1,2")
  assert_eq(snapshot(good).columns[0].name, "x".repeat(4091) + "\n" + field)
  let eof = fixture("continued-eof.csv", prefix + field + "\",id")
  assert_eq(snapshot(eof), snapshot(good))
  for suffix in ["", "\n"] {
    let bad = fixture("bad-tail.csv", prefix + field + "\"x" + suffix)
    let position = 4093 + field.char_length() + 2
    assert_eq(
      invalid_csv(bad),
      "unexpected text after a closing quote at position \{position}",
    )
  }
}

///|
test "escape terminal control characters without altering JSON names" {
  let controls = "note\u{85}\u{9b}31m\u{2028}\u{2029}\u{202e}尾"
  let escaped = "note\\u0085\\u009b31m\\u2028\\u2029\\u202e尾"
  let csv = fixture(
    "controls.csv",
    "transaction_id,amount,settled_at,\{controls}\n",
  )
  let human = command(["check", payments, csv], 0)
  assert_eq(
    human.stdout,
    "Compatible header\nINFO [extra_column] unexpected name \"\{escaped}\" at input column [4]\n",
  )
  assert_eq(check_json(payments, csv, 0).issues[0].name, controls)
  assert_eq(snapshot(csv).columns[3].name, controls)
  let duplicate = invalid_csv(
    fixture("repeated.csv", "\{controls},\{controls}"),
  )
  assert_true(duplicate.contains(escaped))
  assert_false(
    duplicate.contains_any(chars="\u{85}\u{9b}\u{2028}\u{2029}\u{202e}"),
  )
}

///|
test "the 64 KiB limit includes BOM and quoted newlines but excludes record terminators" {
  let full = "\u{feff}" + "x".repeat(65529) + "🧾"
  assert_eq(@utf8.encode(full).length(), 65536)
  let eof = snapshot(fixture("eof.csv", full))
  assert_eq(eof.columns[0].name, full[1:].to_owned())
  for ending in ["\n", "\r", "\r\n"] {
    assert_eq(snapshot(fixture("limit.csv", full + ending)), eof)
  }
  for
    csv in [
      full + "x\n",
      full + "\"\n",
      full + "\u{0}\n",
      "\"" + "x".repeat(65536),
      "\"" + "x".repeat(65535) + "\n\"\n",
    ] {
    assert_eq(
      invalid_csv(fixture("over.csv", csv)),
      "CSV header exceeds 65536 bytes",
    )
  }
}

///|
test "split UTF-8 and escaped quotes do not expose invalid body bytes" {
  let name = "start\r\n" + "x".repeat(4086) + "🧾\"end"
  let quoted = name.replace_all(old="\"", new="\"\"")
  let csv = temporary_file(
    "chunk.csv",
    @utf8.encode("\"\{quoted}\",amount\r\n") + Bytes::make(8192, 0xff),
  )
  assert_eq(snapshot(csv).columns.map(c => c.name), [name, "amount"])
  for pair in [("semicolon", ";"), ("tab", "\t"), ("comma", ",")] {
    let (mode, sep) = pair
    let data = @utf8.encode("\u{feff}\"id\"\{sep}\"备注\r\n跨行\"\r\n") +
      b"\xff\n"
    let path = temporary_file("body.csv", data)
    let contract = @drift.parse_contract(
      command(["snapshot", path, mode], 0).stdout,
    )
    assert_eq(contract.delimiter, mode)
    assert_eq(contract.columns.map(c => c.name), ["id", "备注\r\n跨行"])
  }
}

///|
test "contract byte limit accepts one UTF-8 BOM and rejects overflow or invalid encoding" {
  let json = snapshot(baseline).to_json().stringify()
  let text = "\u{feff}" +
    json.replace(old="{", new="{\"description\":\"月度对账🧾\",")
  let full = @utf8.encode(text)
  let exact = full + Bytes::make(4 * 1024 * 1024 - full.length(), 0x20)
  let path = temporary_file("exact.json", exact)
  assert_eq(command(["check", path, baseline], 0).stdout, "Compatible header\n")
  let overflow = temporary_file("overflow.json", exact + b" ")
  assert_true(invalid_contract(overflow).has_suffix("contract exceeds 4 MiB"))
  let malformed = temporary_file("malformed.json", b"\xff")
  assert_true(invalid_contract(malformed).has_suffix("invalid UTF-8"))
  ignore(invalid_contract(fixture("two-boms.json", "\u{feff}" + text)))
}

///|
test "contract errors locate the broken value without leaking decoder internals" {
  let sample = snapshot(baseline).to_json().stringify()
  let wrong_type = sample.replace(
    old="\"aliases\":[]",
    new="\"aliases\":[\"ID\",42]",
  )
  let message = invalid_contract(fixture("wrong-type.json", wrong_type))
  assert_true(
    message.has_suffix("/columns/0/aliases/1: expected string"),
    msg=message,
  )
  assert_false(message.contains("JsonDecodeError"))
  let missing = sample.replace(old=",\"required\":true", new="")
  let detail = invalid_contract(fixture("missing.json", missing))
  assert_true(
    detail.has_suffix("/columns/0: Missing field required"),
    msg=detail,
  )
  let duplicate = sample.replace(
    old="\"aliases\":[]",
    new="\"aliases\":[\"ID\",\"编号\",\"编号\"]",
  )
  assert_true(
    invalid_contract(fixture("collision.json", duplicate)).has_suffix(
      "(column 1, alias 3, first declared in column 1, alias 2)",
    ),
  )
}

///|
test "unsupported versions and duplicate JSON fields are input errors" {
  let json = snapshot(baseline).to_json().stringify()
  for
    pair in [
      ("\"version\":2", "only contract version 1 is supported"),
      ("\"version\":1.5", "expected integer"),
      ("\"version\":2,\"version\":1", "Duplicate key \"version\""),
    ] {
    let (replacement, expected) = pair
    let changed = json.replace(old="\"version\":1", new=replacement)
    let detail = invalid_contract(fixture("invalid.json", changed))
    assert_true(detail.contains(expected), msg=detail)
  }
  let duplicate = json.replace(
    old="\"required\":true",
    new="\"required\":false,\"required\":true",
  )
  assert_true(
    invalid_contract(fixture("duplicate.json", duplicate)).contains(
      "Duplicate key \"required\"",
    ),
  )
}

///|
test "long diagnostics keep the error and location without splitting a surrogate pair" {
  let huge = "🧾".repeat(4096)
  let csv = invalid_csv(fixture("duplicate.csv", "\{huge},\{huge}"))
  assert_true(csv.contains("[truncated]"))
  assert_true(csv.has_suffix("first declared in column 1)"))
  assert_false(csv.contains("\u{fffd}"))
  assert_true(@utf8.encode(csv).length() < 4096)
  let sample = snapshot(baseline)
  let bad_delimiter = { ..sample, delimiter: huge, }
  let bad_alias = {
    ..sample,
    columns: [{ ..sample.columns[0], aliases: [huge, huge], }],
  }
  for
    item in [
      (bad_delimiter.to_json().stringify(), "unsupported delimiter", "🧾\""),
      (
        bad_alias.to_json().stringify(),
        "declared more than once",
        "column 1, alias 2, first declared in column 1, alias 1)",
      ),
      ("{\"\{huge}\":1,\"\{huge}\":2}", "Duplicate key", "at line 1, column"),
    ] {
    let (json, start, finish) = item
    let message = invalid_contract(fixture("long.json", json))
    assert_true(@utf8.encode(message).length() < 4096)
    assert_true(message.contains(start))
    assert_true(message.contains("[truncated]"))
    assert_true(message.contains(finish))
    assert_false(message.contains("\u{fffd}"))
  }
}

///|
test "stop reading at the first full record even on a short read" {
  let path = fixture("short.csv", "\"a\nb\",c\nbody")
  let mut fields = []
  let reads = with_short_reads(() => {
    fields = try! read_header(path, @drift.Comma)
  })
  assert_eq(reads, 2)
  assert_eq(fields, ["a\nb", "c"])
}

///|
test "human diagnostics use one-based positions for aliases, order and duplicates" {
  let renamed = command(["check", payments, "examples/payments-renamed.csv"], 0)
  assert_true(
    renamed.stdout.contains(
      "INFO [alias_used] input column [2] binds to \"transaction_id\"",
    ),
  )
  assert_true(renamed.stdout.contains("INFO [order_changed] input columns [1]"))
  let csv = fixture("bad-extra.csv", "transaction_id,amount, ,amount\n")
  let result = command(["check", payments, csv], 1)
  assert_true(
    result.stdout.contains(
      "ERROR [blank_header] blank name at input columns [3]",
    ),
  )
  assert_true(
    result.stdout.contains(
      "ERROR [duplicate_header] repeated name \"amount\" at input columns [2,4]",
    ),
  )
  assert_true(
    result.stdout.contains("ERROR [ambiguous_column] input columns [2,4]"),
  )
  let json = check_json(payments, csv, 1)
  assert_eq(json.issues[0].indices, [2])
  assert_eq(json.issues[1].indices, [1, 3])
}

///|
test "a two-byte UTF-8 character after the closing quote is a single position" {
  let csv = fixture("two-byte.csv", "\"🧾\"é\n")
  assert_eq(
    invalid_csv(csv),
    "unexpected text after a closing quote at position 4",
  )
}
