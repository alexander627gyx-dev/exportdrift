///|
priv struct Output {
  status : Int32
  stdout : String
  stderr : String
}

///|
// Normal moon test runs the command in process for coverage. The smoke runner
// supplies a compiled CLI and an explicit Node runtime for end-to-end checks.
extern "js" fn capture(
  argv : String,
  invoke : () -> Int32,
  result : (Int32, String, String) -> Output,
) -> Output =
  #| (argv, local, result) => {
  #|   const cli = process.env.EXPORTDRIFT_CLI;
  #|   if (cli) {
  #|     const child = process.getBuiltinModule("node:child_process").spawnSync(
  #|       process.env.EXPORTDRIFT_NODE || process.execPath, [cli, ...JSON.parse(argv)],
  #|       { encoding: "utf8", timeout: 120000, maxBuffer: 4194304 });
  #|     if (child.error) throw child.error;
  #|     if (child.status === null) throw Error(child.signal);
  #|     return result(child.status, child.stdout, child.stderr);
  #|   }
  #|   const out = process.stdout.write, err = process.stderr.write;
  #|   let stdout = "", stderr = "";
  #|   try {
  #|     process.stdout.write = text => { stdout += text; return true; };
  #|     process.stderr.write = text => { stderr += text; return true; };
  #|     const status = local();
  #|     return result(status, stdout, stderr);
  #|   } finally {
  #|     process.stdout.write = out;
  #|     process.stderr.write = err;
  #|   }
  #| }

///|
fn invoke_command(args : Array[String], expected : Int32) -> Output raise {
  let argv = ToJson::to_json(args).stringify()
  let output = capture(argv, () => execute(argv), (status, stdout, stderr) => {
    status,
    stdout,
    stderr,
  })
  assert_eq(output.status, expected, msg="\{argv} \{output.stderr}")
  output
}

///|
fn command(args : Array[String], expected : Int32) -> Output raise {
  let output = invoke_command(args, expected)
  if expected == 2 {
    assert_eq(output.stdout, "")
    assert_false(output.stderr.is_empty())
  } else {
    assert_eq(output.stderr, "")
  }
  output
}

///|
extern "js" fn create_workspace() -> String =
  #| () => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const join = process.getBuiltinModule("node:path").join;
  #|   const dir = fs.mkdtempSync(join(process.getBuiltinModule("node:os").tmpdir(), "exportdrift-"));
  #|   process.once("exit", () => {
  #|     fs.rmSync(dir, { recursive: true, force: true });
  #|   });
  #|   return dir;
  #| }

///|
let workspace : String = create_workspace()

///|
extern "js" fn write_fixture(
  dir : String,
  name : String,
  data : Bytes,
) -> String =
  #| (dir, name, data) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const path = process.getBuiltinModule("node:path").join(dir, name);
  #|   fs.mkdirSync(process.getBuiltinModule("node:path").dirname(path), { recursive: true });
  #|   fs.writeFileSync(path, data);
  #|   return path;
  #| }

///|
fn temporary_file(name : String, data : Bytes) -> String {
  write_fixture(workspace, name, data)
}

///|
fn fixture(name : String, text : String) -> String {
  temporary_file(name, @utf8.encode(text))
}

///|
let baseline = "examples/payments-baseline.csv"

///|
let payments = "examples/payments-contract.json"

///|
fn snapshot(path : String) -> @drift.Contract raise {
  @drift.parse_contract(command(["snapshot", path], 0).stdout)
}

///|
fn invalid_csv(path : String) -> String raise {
  let error = command(["snapshot", path], 2).stderr
  let label = "CSV \{Json(path).stringify()}: "
  assert_true(error.has_prefix(label))
  assert_true(error.has_suffix("\n"))
  let detail = error[label.length():error.length() - 1].to_owned()
  assert_false(detail.contains_any(chars="\r\n"))
  detail
}

///|
fn invalid_contract(path : String) -> String raise {
  let error = command(["check", path, baseline, "--json"], 2).stderr
  assert_true(error.has_prefix("Contract \{Json(path).stringify()}: "))
  error.trim_end().to_owned()
}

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
#derive(FromJson, Eq, Debug)
priv struct ObservedBinding {
  name : String
  observed : String
  index : Int32
}

///|
#derive(FromJson)
priv struct ObservedIssue {
  code : String
  name : String
  indices : Array[Int32]
  blocking : Bool
}

///|
#derive(FromJson)
priv struct ObservedReport {
  compatible : Bool
  mapping : Array[ObservedBinding]
  issues : Array[ObservedIssue]
}

///|
fn check_json(
  contract : String,
  csv : String,
  expected : Int32,
) -> ObservedReport raise {
  let output = command(["check", contract, csv, "--json"], expected)
  let report : ObservedReport = @json.from_json(
    @json.parse(output.stdout, reject_duplicate_keys=true),
  )
  assert_eq(report.compatible, expected == 0)
  assert_eq(report.issues.any(issue => issue.blocking), expected == 1)
  report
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
// Simulate a stale size hint and two short reads within one logical record.
// Restore both methods before any other test or the runner performs I/O.
extern "js" fn with_short_reads(invoke : () -> Unit) -> Int32 =
  #| invoke => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const { fstatSync, readSync } = fs;
  #|   let reads = 0;
  #|   try {
  #|     fs.fstatSync = fd => Object.assign(fstatSync(fd), { size: 3 });
  #|     fs.readSync = (fd, buf, offset, length, pos) => {
  #|       if (++reads > 2) throw Error("read past header");
  #|       return readSync(fd, buf, offset, Math.min(length, 4), pos);
  #|     };
  #|     invoke();
  #|     return reads;
  #|   } finally {
  #|     fs.fstatSync = fstatSync;
  #|     fs.readSync = readSync;
  #|   }
  #| }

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

///|
extern "js" fn create_batch_dir(prefix : String) -> String =
  #| (prefix) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const path = process.getBuiltinModule("node:path");
  #|   const dir = fs.mkdtempSync(path.join(process.getBuiltinModule("node:os").tmpdir(), prefix));
  #|   return dir;
  #| }

///|
extern "js" fn remove_dir_recursive(dir : String) -> Unit =
  #| (dir) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   fs.rmSync(dir, { recursive: true, force: true });
  #| }

///|
extern "js" fn write_nested_bytes(
  root : String,
  rel : String,
  data : Bytes,
) -> String =
  #| (root, rel, data) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const path = process.getBuiltinModule("node:path");
  #|   const full = path.join(root, ...rel.split("/"));
  #|   fs.mkdirSync(path.dirname(full), { recursive: true });
  #|   fs.writeFileSync(full, data);
  #|   return full;
  #| }

///|
extern "js" fn path_exists(path : String) -> Bool =
  #| (p) => process.getBuiltinModule("node:fs").existsSync(p)

///|
extern "js" fn read_utf8_file(path : String) -> String =
  #| (p) => process.getBuiltinModule("node:fs").readFileSync(p, "utf8")

///|
test "batch CLI inspects nested directories, isolates errors, filters, and retries failed files" {
  let dir = create_batch_dir("exportdrift-batch-e2e-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/ok-baseline.csv",
      @utf8.encode(
        "transaction_id,amount,settled_at,note\nP1,10,2026-12-01,ok\n",
      ),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/ok-renamed.csv",
      @utf8.encode(
        "金额,交易编号,入账日期,extra\n10,P1,2026-12-01,x\n",
      ),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/broken-drift.csv",
      @utf8.encode("transaction_id,settled_at\nP1,2026-12-01\n"),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/broken-quote.csv",
      @utf8.encode("\"transaction_id,amount\n"),
    ),
  )
  ignore(
    write_nested_bytes(dir, "2026/12/broken-utf8.csv", b"\xff\xfe,amount\n"),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/archive/old-bad.csv",
      @utf8.encode("bad_only\n"),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "2026/12/notes.txt",
      @utf8.encode("ignored text file\n"),
    ),
  )

  let report_file = node_join_path(dir, "batch-report.json")
  // Full scan excluding archive writes atomic report and returns exit code 1.
  let first = command(
    [
      "batch", payments, dir, "--exclude-path", "**/archive/**", "--json", "--out",
      report_file,
    ],
    1,
  )
  assert_eq(first.stdout, "")
  assert_true(path_exists(report_file))

  // Refuses to overwrite an existing --out target.
  let overwrite = command(
    [
      "batch", payments, dir, "--exclude-path", "**/archive/**", "--json", "--out",
      report_file,
    ],
    2,
  )
  assert_true(overwrite.stderr.contains("already exists"))

  let saved_json = read_utf8_file(report_file)
  let failed = @drift.extract_failed_paths(saved_json)
  assert_eq(failed, [
    "2026/12/broken-drift.csv", "2026/12/broken-quote.csv", "2026/12/broken-utf8.csv",
  ])

  // Filter to only ok-* files -> exit code 0 and text report passes.
  let only_ok = command(
    ["batch", payments, dir, "--name", "ok-*", "--path", "2026/12/*"],
    0,
  )
  assert_true(only_ok.stdout.contains("Batch inspection PASSED"))
  assert_true(only_ok.stdout.contains("compatible=2"))

  // Repair all 3 failed files and retry solely from the saved JSON report.
  for rel in failed {
    ignore(
      write_nested_bytes(
        dir,
        rel,
        @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
      ),
    )
  }
  let retried = command(
    ["batch", payments, dir, "--retry-from", report_file, "--json"],
    0,
  )
  assert_true(retried.stdout.contains("\"compatible\": 3"))
  assert_true(retried.stdout.contains("\"complete\": true"))
  assert_true(retried.stdout.contains("\"cancelled\": false"))
  remove_dir_recursive(dir)
}

///|
test "batch CLI cancellation returns exit code 2 and never publishes partial output" {
  let dir = create_batch_dir("exportdrift-batch-cancel-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "a.csv",
      @utf8.encode("transaction_id,amount,settled_at\n"),
    ),
  )
  ignore(
    write_nested_bytes(
      dir,
      "b.csv",
      @utf8.encode("transaction_id,amount,settled_at\n"),
    ),
  )
  let out_file = node_join_path(dir, "never-created.json")
  let opts = parse_batch_args([payments, dir, "--json", "--out", out_file][:])
  let token = @drift.CancellationToken::new()
  token.cancel()
  let status = run_batch_with_cancel(opts, token)
  assert_eq(status, 2)
  assert_false(path_exists(out_file))
  remove_dir_recursive(dir)
}

///|
test "batch CLI scales cleanly across 250 real nested files with mixed faults" {
  let dir = create_batch_dir("exportdrift-batch-scale-")
  errdefer remove_dir_recursive(dir)
  for i = 0; i < 245; i = i + 1 {
    let bucket = i % 5
    let rel = "shard-\{bucket}/export-\{i.to_string().pad_start(3, '0')}.csv"
    let content = if i % 2 == 0 {
      "transaction_id,amount,settled_at\nP\{i},10,2026-12-01\n"
    } else {
      "交易编号,金额,入账日期\nP\{i},20,2026-12-01\n"
    }
    ignore(write_nested_bytes(dir, rel, @utf8.encode(content)))
  }
  for j = 0; j < 5; j = j + 1 {
    let rel = "faults/fault-\{j}.csv"
    let payload = match j {
      0 => @utf8.encode("transaction_id\n")
      1 => @utf8.encode("\"unclosed,amount\n")
      2 => b"\xff\xfe\n"
      3 => @utf8.encode("\r\n")
      _ => @utf8.encode("transaction_id,交易编号,amount,settled_at\n")
    }
    ignore(write_nested_bytes(dir, rel, payload))
  }
  let out = command(["batch", payments, dir, "--json"], 1)
  let parsed = @json.parse(out.stdout, reject_duplicate_keys=true)
  guard parsed is Object(root) else { fail("expected object") }
  guard root.get("summary") is Some(summary_json) else {
    fail("expected summary")
  }
  let summary : @drift.BatchSummary = @json.from_json(summary_json)
  assert_eq(summary.total_discovered, 250)
  assert_eq(summary.total_selected, 250)
  assert_eq(summary.processed, 250)
  assert_eq(summary.compatible, 245)
  assert_eq(summary.incompatible, 2)
  assert_eq(summary.parse_errors, 2)
  assert_eq(summary.read_errors, 1)
  assert_true(summary.complete)
  assert_false(summary.cancelled)
  remove_dir_recursive(dir)
}

///|
test "diff CLI classifies compatible, manual-review, and breaking changes with CI exit codes" {
  let old_contract = read_contract(payments).contract()
  let compat_contract : @drift.Contract = {
    ..old_contract,
    columns: [
      {
        name: "payment_id",
        aliases: ["transaction_id", "交易编号", "Payment ID"],
        required: true,
      },
      old_contract.columns[1],
      old_contract.columns[2],
      old_contract.columns[3],
      { name: "currency", aliases: ["币种"], required: false, },
    ],
  }
  let review_contract : @drift.Contract = {
    ..old_contract,
    columns: [
      old_contract.columns[0],
      old_contract.columns[1],
      old_contract.columns[2],
      { name: "notes", aliases: [], required: false, },
    ],
  }
  let breaking_contract : @drift.Contract = {
    ..old_contract,
    delimiter: "semicolon",
    allow_extra: false,
  }

  let compat_path = fixture(
    "diff-compat.json",
    compat_contract.to_json().stringify(),
  )
  let review_path = fixture(
    "diff-review.json",
    review_contract.to_json().stringify(),
  )
  let breaking_path = fixture(
    "diff-breaking.json",
    breaking_contract.to_json().stringify(),
  )

  let ok_res = command(["diff", payments, compat_path, "--json"], 0)
  let ok_diff : @drift.ContractDiff = @json.from_json(
    @json.parse(ok_res.stdout, reject_duplicate_keys=true),
  )
  assert_false(ok_diff.is_breaking())

  // Same evolution is breaking for downstream consumers still on old contract.
  ignore(
    command(["diff", payments, compat_path, "--direction", "downstream"], 1),
  )

  // Manual review passes by default (exit 0) and blocks CI with --fail-on-review (exit 1).
  let review_text = command(["diff", payments, review_path], 0).stdout
  assert_true(review_text.contains("MANUAL REVIEW"))
  assert_true(review_text.contains("rename_candidate"))
  ignore(command(["diff", payments, review_path, "--fail-on-review"], 1))

  // Breaking contract returns exit 1 and writes stable JSON when --out is given.
  let dir = create_batch_dir("exportdrift-diff-out-")
  errdefer remove_dir_recursive(dir)
  let out_path = node_join_path(dir, "diff.json")
  ignore(
    command(["diff", payments, breaking_path, "--json", "--out", out_path], 1),
  )
  assert_true(read_utf8_file(out_path).contains("\"DelimiterChanged\""))
  // Invalid direction returns exit 2.
  ignore(command(["diff", payments, compat_path, "--direction", "sideways"], 2))
  remove_dir_recursive(dir)
}

///|
extern "js" fn count_stage_files(dir : String) -> Int32 =
  #| (dir) => process.getBuiltinModule("node:fs").readdirSync(dir).filter(n => n.includes(".exportdrift-stage-")).length

///|
test "normalize CLI rewrites real CSV, enforces no-overwrite, isolates errors, and leaves no stage files" {
  let dir = create_batch_dir("exportdrift-norm-e2e-")
  errdefer remove_dir_recursive(dir)
  let raw_csv = "\u{feff}\"Amount, CNY\",交易编号,入账日期,extra_col\r\n" +
    "\"1,000.00\",TX-1,2026-12-01,\"memo\nwith \"\"quotes\"\"\"\r\n" +
    "250.50,TX-2,2026-12-02,\r\n"
  let in_path = write_nested_bytes(dir, "in.csv", @utf8.encode(raw_csv))
  let out_path = node_join_path(dir, "normalized.csv")

  let res = command(
    [
      "normalize", payments, in_path, "--out", out_path, "--extra", "keep", "--delimiter",
      "semicolon", "--default", "note=MISSING", "--json",
    ],
    0,
  )
  let stats : @drift.NormalizeStats = @json.from_json(
    @json.parse(res.stdout, reject_duplicate_keys=true),
  )
  assert_eq(stats.data_rows, 2)
  assert_eq(stats.output_columns, 5)
  assert_eq(stats.output_delimiter, "semicolon")
  assert_eq(count_stage_files(dir), 0)

  // Re-parse the written file to confirm round-trip data integrity.
  let written = read_utf8_file(out_path)
  let reparsed : Array[Array[String]] = []
  @drift.CsvStreamParser::new(Semicolon).feed(written, eof=true, (_, _, f) => {
    reparsed.push(f)
  })
  assert_eq(reparsed.length(), 3)
  assert_eq(reparsed[0], [
    "transaction_id", "amount", "settled_at", "note", "extra_col",
  ])
  assert_eq(reparsed[1], [
    "TX-1", "1,000.00", "2026-12-01", "MISSING", "memo\nwith \"quotes\"",
  ])
  assert_eq(reparsed[2], ["TX-2", "250.50", "2026-12-02", "MISSING", ""])

  // Refuse to overwrite existing output file without touching it.
  let overwrite = command(
    ["normalize", payments, in_path, "--out", out_path],
    2,
  )
  assert_true(overwrite.stderr.contains("already exists"))
  assert_eq(read_utf8_file(out_path), written)
  assert_eq(count_stage_files(dir), 0)

  // Reject extra columns policy exits 1 and creates no output/stage files.
  let reject_out = node_join_path(dir, "rejected.csv")
  let rejected = command(
    ["normalize", payments, in_path, "--out", reject_out, "--extra", "reject"],
    1,
  )
  assert_false(path_exists(reject_out))
  assert_eq(count_stage_files(dir), 0)
  assert_true(rejected.stdout.contains("extra columns rejected"))

  // Row width mismatch fails with exit 2 and leaves no partial output or stage file.
  let bad_width_in = write_nested_bytes(
    dir,
    "bad-width.csv",
    @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\nP2,20\n"),
  )
  let bad_width_out = node_join_path(dir, "bad-width-out.csv")
  let bad_res = command(
    ["normalize", payments, bad_width_in, "--out", bad_width_out],
    2,
  )
  assert_true(bad_res.stderr.contains("row width mismatch at record 3"))
  assert_false(path_exists(bad_width_out))
  assert_eq(count_stage_files(dir), 0)

  // Cancellation aborts safely without publishing output or leaving stage artifacts.
  let cancel_out = node_join_path(dir, "cancelled.csv")
  let cancel_opts = parse_normalize_args(
    [payments, in_path, "--out", cancel_out][:],
  )
  let token = @drift.CancellationToken::new()
  token.cancel()
  assert_eq(run_normalize_with_cancel(cancel_opts, token), 2)
  assert_false(path_exists(cancel_out))
  assert_eq(count_stage_files(dir), 0)

  // Source file remains intact byte-for-byte.
  assert_eq(read_utf8_file(in_path), raw_csv)
  remove_dir_recursive(dir)
}

///|
test "strict mode, min match thresholds, contract typo detection, and delimiter mismatch work consistently across CLI commands" {
  let loose_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号"],"required":false},
    #|   {"name":"amount","aliases":["金额"],"required":false},
    #|   {"name":"settled_at","aliases":["入账日期"],"required":false},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let loose_path = fixture("loose-optional.json", loose_json)
  let unrelated_csv = fixture("unrelated.csv", "foo,bar,baz\n1,2,3\n")
  let wrong_delim_csv = fixture(
    "wrong-delim.csv", "transaction_id;amount;settled_at\nP1;10;2026-12-01\n",
  )
  let partial_csv = fixture(
    "partial.csv", "transaction_id,amount,extra\nP1,10,x\n",
  )
  let suspicious_csv = fixture(
    "suspicious.csv", "transaction_id,amount\u{200b}, settled_at \nP1,10,2026-12-01\n",
  )

  // Lenient check keeps exit 0 on loose contract but emits zero_matched_columns info diagnostic.
  let lenient_out = command(["check", loose_path, unrelated_csv], 0).stdout
  assert_true(lenient_out.contains("INFO [zero_matched_columns]"))

  // Strict check blocks zero-match, delimiter mismatch, and suspicious names with exit 1.
  let strict_zero = command(["check", loose_path, unrelated_csv, "--strict"], 1).stdout
  assert_true(strict_zero.contains("ERROR [zero_matched_columns]"))

  let strict_delim = command(
      ["check", loose_path, wrong_delim_csv, "--strict"],
      1,
    ).stdout
  assert_true(strict_delim.contains("ERROR [suspected_delimiter_mismatch]"))
  assert_true(strict_delim.contains("\"semicolon\""))

  let strict_suspicious = command(
      ["check", loose_path, suspicious_csv, "--strict"],
      1,
    ).stdout
  assert_true(strict_suspicious.contains("ERROR [invisible_char_header]"))
  assert_true(strict_suspicious.contains("ERROR [edge_whitespace_header]"))

  // Threshold options enforce min matched count and ratio cleanly.
  ignore(command(["check", loose_path, partial_csv, "--min-matched", "2"], 0))
  let low_cnt = command(
      ["check", loose_path, partial_csv, "--min-matched", "3"],
      1,
    ).stdout
  assert_true(low_cnt.contains("ERROR [min_matched_columns]"))

  ignore(
    command(["check", loose_path, partial_csv, "--min-match-ratio", "0.5"], 0),
  )
  let low_ratio = command(
      ["check", loose_path, partial_csv, "--min-match-ratio", "0.75"],
      1,
    ).stdout
  assert_true(low_ratio.contains("ERROR [min_match_ratio]"))

  // Contract typos fail even without --strict; unknown metadata fails with --strict / --reject-unknown-fields.
  let typo_path = fixture(
    "typo-contract.json",
    loose_json.replace(
      old="\"allow_extra\":true",
      new="\"allow_extra\":true,\"allow_extras\":false",
    ),
  )
  assert_true(
    invalid_contract(typo_path).contains("did you mean \"allow_extra\""),
  )

  let meta_path = fixture(
    "meta-contract.json",
    loose_json.replace(old="{", new="{\"description\":\"demo\","),
  )
  ignore(command(["check", meta_path, partial_csv], 0))
  let strict_meta = command(["check", meta_path, partial_csv, "--strict"], 2)
  assert_true(
    strict_meta.stderr.contains("unknown contract field \"description\""),
  )

  // Batch & normalize enforce identical --strict protection.
  let dir = create_batch_dir("exportdrift-strict-e2e-")
  errdefer remove_dir_recursive(dir)
  ignore(write_nested_bytes(dir, "bad.csv", @utf8.encode("foo,bar\n1,2\n")))
  ignore(command(["batch", loose_path, dir, "--strict"], 1))
  let blocked_out = node_join_path(dir, "blocked.csv")
  ignore(
    command(
      ["normalize", loose_path, unrelated_csv, "--out", blocked_out, "--strict"],
      1,
    ),
  )
  assert_false(path_exists(blocked_out))
  remove_dir_recursive(dir)
}

///|
fn command_in_process(args : Array[String], expected : Int32) -> Output raise {
  let argv = ToJson::to_json(args).stringify()
  let output = capture_in_process(() => execute(argv), (status, stdout, stderr) => {
    status,
    stdout,
    stderr,
  })
  assert_eq(output.status, expected, msg="\{argv} \{output.stderr}")
  if expected == 2 {
    assert_eq(output.stdout, "")
    assert_false(output.stderr.is_empty())
  } else {
    assert_eq(output.stderr, "")
  }
  output
}

///|
extern "js" fn capture_in_process(
  invoke : () -> Int32,
  result : (Int32, String, String) -> Output,
) -> Output =
  #| (local, result) => {
  #|   const out = process.stdout.write, err = process.stderr.write;
  #|   let stdout = "", stderr = "";
  #|   try {
  #|     process.stdout.write = text => { stdout += text; return true; };
  #|     process.stderr.write = text => { stderr += text; return true; };
  #|     const status = local();
  #|     return result(status, stdout, stderr);
  #|   } finally {
  #|     process.stdout.write = out;
  #|     process.stderr.write = err;
  #|   }
  #| }

///|
extern "js" fn create_empty_subdir(root : String, rel : String) -> String =
  #| (root, rel) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const path = process.getBuiltinModule("node:path");
  #|   const full = path.join(root, ...rel.split("/"));
  #|   fs.mkdirSync(full, { recursive: true });
  #|   return full;
  #| }

///|
// Inject deterministic directory read/delete faults cross-platform (Windows & Linux)
// and unconditionally restore fs methods in finally.
// rules_json format: [{"target": "<abs path>", "op": "eacces" | "delete_on_enter"}]
extern "js" fn with_dir_faults(
  rules_json : String,
  invoke : () -> Unit,
) -> Unit =
  #| (rulesJson, invoke) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const path = process.getBuiltinModule("node:path");
  #|   const rules = JSON.parse(rulesJson).map(r => ({
  #|     target: path.resolve(r.target),
  #|     op: r.op,
  #|   }));
  #|   const origReaddir = fs.readdirSync;
  #|   try {
  #|     fs.readdirSync = (targetPath, options) => {
  #|       const resolved = path.resolve(String(targetPath));
  #|       for (const rule of rules) {
  #|         if (resolved === rule.target) {
  #|           if (rule.op === "delete_on_enter") {
  #|             fs.rmSync(resolved, { recursive: true, force: true });
  #|             return origReaddir(targetPath, options);
  #|           }
  #|           const err = new Error("EACCES: permission denied, scandir '" + String(targetPath) + "'");
  #|           err.code = "EACCES";
  #|           throw err;
  #|         }
  #|       }
  #|       return origReaddir(targetPath, options);
  #|     };
  #|     invoke();
  #|   } finally {
  #|     fs.readdirSync = origReaddir;
  #|   }
  #| }

///|
test "normalize CLI blocks zero-match data loss by default, rejects default masking, and warns on opt-in" {
  let dir = create_batch_dir("exportdrift-norm-zero-")
  errdefer remove_dir_recursive(dir)
  let contract_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":false}],"allow_extra":true,"enforce_order":false}
  let contract_path = write_nested_bytes(
    dir,
    "contract.json",
    @utf8.encode(contract_json),
  )
  let raw_csv = "product,price\napple,10\npear,22\n"
  let in_path = write_nested_bytes(dir, "input.csv", @utf8.encode(raw_csv))
  let out_path = node_join_path(dir, "output.csv")

  // Exact reproduction: default normalize refuses zero-match output (exit 1) and never creates output.csv.
  let blocked = command(
    ["normalize", contract_path, in_path, "--out", out_path, "--json"],
    1,
  )
  assert_false(path_exists(out_path))
  assert_eq(count_stage_files(dir), 0)
  let blocked_json = @json.parse(blocked.stdout, reject_duplicate_keys=true)
  guard blocked_json is Object(obj) else { fail("expected JSON object") }
  assert_eq(obj.get("normalized"), Some(Json::boolean(false)))
  guard obj.get("error") is Some(String(err_msg)) else {
    fail("expected error")
  }
  assert_true(err_msg.contains("zero_matched_columns"))
  assert_true(err_msg.contains("--allow-zero-matches"))

  // Configuring --default must NOT mask zero real matched columns.
  let defaulted = command(
    [
      "normalize", contract_path, in_path, "--out", out_path, "--default", "id=FALLBACK",
    ],
    1,
  )
  assert_false(path_exists(out_path))
  assert_true(defaulted.stdout.contains("zero_matched_columns"))

  // Existing target file stays completely untouched when normalization fails.
  let existing_out = write_nested_bytes(
    dir,
    "existing.csv",
    @utf8.encode("keep-me\n"),
  )
  ignore(
    command(["normalize", contract_path, in_path, "--out", existing_out], 2),
  )
  assert_eq(read_utf8_file(existing_out), "keep-me\n")

  // Explicit --allow-zero-matches permits conversion with explicit data-loss warning.
  let drop_out = node_join_path(dir, "drop-allowed.csv")
  let drop_res = command(
    [
      "normalize", contract_path, in_path, "--out", drop_out, "--allow-zero-matches",
      "--json",
    ],
    0,
  )
  let drop_stats : @drift.NormalizeStats = @json.from_json(
    @json.parse(drop_res.stdout, reject_duplicate_keys=true),
  )
  assert_eq(drop_stats.mapped_columns, 0)
  assert_eq(drop_stats.dropped_extra_columns, 2)
  assert_false(drop_stats.warnings.is_empty())
  assert_true(
    drop_stats.warnings[0].contains("all 2 input column(s) were dropped"),
  )

  // Text mode surfaces WARNING lines when explicit --allow-zero-matches is used.
  let text_out = node_join_path(dir, "text-allowed.csv")
  let text_res = command(
    [
      "normalize", contract_path, in_path, "--out", text_out, "--extra", "keep",
      "--allow-zero-matches",
    ],
    0,
  )
  assert_true(text_res.stdout.contains("WARNING:"))
  assert_true(read_utf8_file(text_out).contains("id,product,price\n"))

  // --extra reject with --allow-zero-matches still rejects undeclared columns (exit 1).
  let reject_out = node_join_path(dir, "reject-zero.csv")
  ignore(
    command(
      [
        "normalize", contract_path, in_path, "--out", reject_out, "--extra", "reject",
        "--allow-zero-matches",
      ],
      1,
    ),
  )
  assert_false(path_exists(reject_out))

  // --min-matched and --min-match-ratio count only real matched columns, not defaults.
  let two_col_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":false},{"name":"note","aliases":[],"required":false}],"allow_extra":true,"enforce_order":false}
  let two_col_contract = write_nested_bytes(
    dir,
    "two-col.json",
    @utf8.encode(two_col_json),
  )
  let partial_in = write_nested_bytes(
    dir,
    "partial.csv",
    @utf8.encode("id,extra\n1,x\n"),
  )
  let min_fail_out = node_join_path(dir, "min-fail.csv")
  let min_fail = command(
    [
      "normalize", two_col_contract, partial_in, "--out", min_fail_out, "--default",
      "note=N/A", "--min-matched", "2",
    ],
    1,
  )
  assert_false(path_exists(min_fail_out))
  assert_true(min_fail.stdout.contains("min_matched_columns"))

  let ratio_fail_out = node_join_path(dir, "ratio-fail.csv")
  let ratio_fail = command(
    [
      "normalize", two_col_contract, partial_in, "--out", ratio_fail_out, "--default",
      "note=N/A", "--min-match-ratio", "0.75",
    ],
    1,
  )
  assert_false(path_exists(ratio_fail_out))
  assert_true(ratio_fail.stdout.contains("min_match_ratio"))

  let min_ok_out = node_join_path(dir, "min-ok.csv")
  ignore(
    command(
      [
        "normalize", two_col_contract, partial_in, "--out", min_ok_out, "--default",
        "note=N/A", "--min-matched", "1", "--min-match-ratio", "0.5",
      ],
      0,
    ),
  )
  assert_eq(read_utf8_file(min_ok_out), "id,note\n1,N/A\n")

  // Source input remains untouched byte-for-byte.
  assert_eq(read_utf8_file(in_path), raw_csv)
  assert_eq(count_stage_files(dir), 0)
  remove_dir_recursive(dir)
}

///|
test "batch CLI isolates directory scan failures across all 9 real failure scenarios and recovers via retry" {
  let dir = create_batch_dir("exportdrift-dir-faults-")
  errdefer remove_dir_recursive(dir)
  ignore(
    write_nested_bytes(
      dir,
      "ok/valid.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
    ),
  )
  let single_bad = node_join_path(dir, "restricted")
  ignore(
    write_nested_bytes(
      dir,
      "restricted/hidden-bad.csv",
      @utf8.encode("only_wrong_col\n1\n"),
    ),
  )
  let nested_bad = node_join_path(dir, "deep/level1/locked")
  ignore(
    write_nested_bytes(
      dir,
      "deep/level1/locked/nested-bad.csv",
      @utf8.encode("only_wrong_col\n2\n"),
    ),
  )
  let vanish_dir = node_join_path(dir, "vanishing")
  ignore(
    write_nested_bytes(
      dir,
      "vanishing/temp.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP2,20,2026-12-01\n"),
    ),
  )

  let parse_summary = fn(
    stdout_text : String,
  ) -> (@drift.BatchSummary, Array[@drift.ScanError]) raise {
    let parsed = @json.parse(stdout_text, reject_duplicate_keys=true)
    guard parsed is Object(root) else { fail("expected JSON object") }
    guard root.get("summary") is Some(sj) else { fail("missing summary") }
    guard root.get("scan_errors") is Some(sej) else {
      fail("missing scan_errors")
    }
    (@json.from_json(sj), @json.from_json(sej))
  }

  // Scenario 1: Unreadable root directory -> exit 1, complete=false, scan_complete=false, root_read_error.
  let root_rules = ToJson::to_json([
    { "target": Json::string(dir), "op": Json::string("eacces") },
  ]).stringify()
  let mut s1_out = ""
  with_dir_faults(root_rules, () => {
    s1_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s1, e1) = parse_summary(s1_out)
  assert_eq(s1.scan_errors, 1)
  assert_false(s1.scan_complete)
  assert_false(s1.complete)
  assert_true(s1.finished)
  assert_eq(s1.empty_reason, Some("scan_failed"))
  assert_eq(e1[0].path, ".")
  assert_eq(e1[0].kind, "root_read_error")
  assert_false(s1_out.contains(dir))

  // Scenario 2 & 6: Single unreadable subdir mixed with valid files (and filter must NOT hide scan error!).
  let single_rules = ToJson::to_json([
    { "target": Json::string(single_bad), "op": Json::string("eacces") },
  ]).stringify()
  let report_file = node_join_path(dir, "scan-fail-report.json")
  let mut s2_text = ""
  with_dir_faults(single_rules, () => {
    ignore(
      try! command_in_process(
        [
          "batch", payments, dir, "--name", "valid*", "--json", "--out", report_file,
        ],
        1,
      ),
    )
    s2_text = try! command_in_process(
        ["batch", payments, dir, "--name", "valid*"],
        1,
      ).stdout
  })
  let s2_json = read_utf8_file(report_file)
  let (s2, e2) = parse_summary(s2_json)
  assert_eq(s2.compatible, 1)
  assert_eq(s2.scan_errors, 1)
  assert_false(s2.scan_complete)
  assert_false(s2.complete)
  assert_eq(e2[0].path, "restricted")
  assert_eq(e2[0].kind, "directory_read_error")
  assert_true(s2_text.contains("INCOMPLETE (directory scan errors)"))
  assert_true(s2_text.contains("[DirectoryScanError]"))
  assert_true(s2_text.contains("restricted"))

  // Scenario 3: Multi-level nested unreadable directory.
  let nested_rules = ToJson::to_json([
    { "target": Json::string(nested_bad), "op": Json::string("eacces") },
  ]).stringify()
  let mut s3_out = ""
  with_dir_faults(nested_rules, () => {
    s3_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s3, e3) = parse_summary(s3_out)
  assert_eq(s3.scan_errors, 1)
  assert_false(s3.complete)
  assert_eq(e3[0].path, "deep/level1/locked")
  assert_eq(e3[0].kind, "directory_read_error")

  // Scenario 4: Multiple unreadable directories simultaneously -> sibling ok/ still checked.
  let multi_rules = ToJson::to_json([
    { "target": Json::string(single_bad), "op": Json::string("eacces") },
    { "target": Json::string(nested_bad), "op": Json::string("eacces") },
  ]).stringify()
  let mut s4_out = ""
  with_dir_faults(multi_rules, () => {
    s4_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s4, e4) = parse_summary(s4_out)
  assert_eq(s4.scan_errors, 2)
  assert_true(s4.compatible >= 1)
  assert_false(s4.complete)
  assert_eq(e4.map(fn(x) { x.path }), ["deep/level1/locked", "restricted"])

  // Scenario 5: Directory deleted mid-scan -> recorded as directory_missing, exit 1.
  let vanish_rules = ToJson::to_json([
    {
      "target": Json::string(vanish_dir),
      "op": Json::string("delete_on_enter"),
    },
  ]).stringify()
  let mut s5_out = ""
  with_dir_faults(vanish_rules, () => {
    s5_out = try! command_in_process(["batch", payments, dir, "--json"], 1).stdout
  })
  let (s5, e5) = parse_summary(s5_out)
  assert_eq(s5.scan_errors, 1)
  assert_false(s5.complete)
  assert_eq(e5[0].path, "vanishing")
  assert_eq(e5[0].kind, "directory_missing")

  // Scenario 7 & 9: All directories unreadable vs genuinely empty directory.
  let all_fail_dir = create_batch_dir("exportdrift-all-unreadable-")
  errdefer remove_dir_recursive(all_fail_dir)
  let sub_a = create_empty_subdir(all_fail_dir, "a")
  let sub_b = create_empty_subdir(all_fail_dir, "b")
  let all_fail_rules = ToJson::to_json([
    { "target": Json::string(sub_a), "op": Json::string("eacces") },
    { "target": Json::string(sub_b), "op": Json::string("eacces") },
  ]).stringify()
  let mut s7_out = ""
  with_dir_faults(all_fail_rules, () => {
    s7_out = try! command_in_process(
        ["batch", payments, all_fail_dir, "--json"],
        1,
      ).stdout
  })
  let (s7, _) = parse_summary(s7_out)
  assert_eq(s7.scan_errors, 2)
  assert_eq(s7.total_selected, 0)
  assert_false(s7.complete)
  assert_eq(s7.empty_reason, Some("scan_failed"))

  // Scenario 9: Genuinely empty directory (lenient -> exit 0, complete=true, empty_directory; strict -> exit 1, empty_failed=true).
  let empty_dir = create_batch_dir("exportdrift-truly-empty-")
  errdefer remove_dir_recursive(empty_dir)
  let empty_lenient = command(["batch", payments, empty_dir, "--json"], 0).stdout
  let (s9_l, _) = parse_summary(empty_lenient)
  assert_true(s9_l.complete)
  assert_true(s9_l.scan_complete)
  assert_eq(s9_l.scan_errors, 0)
  assert_false(s9_l.empty_failed)
  assert_eq(s9_l.empty_reason, Some("empty_directory"))

  // Scenario 8: Directory recovers -> retry rescans failed directory, catches hidden-bad.csv, then passes after repair.
  let retry_report_2 = node_join_path(dir, "retry-after-recovery.json")
  let recovery_fail_report = node_join_path(dir, "restricted-fail-report.json")
  // Create a report where restricted/ failed without --name filter so hidden-bad.csv is in scope.
  with_dir_faults(single_rules, () => {
    ignore(
      try! command_in_process(
        [
          "batch", payments, dir, "--exclude-path", "deep/**", "--json", "--out",
          recovery_fail_report,
        ],
        1,
      ),
    )
  })
  // Now restricted/ is readable again -> --retry-from rescans restricted/ and catches hidden-bad.csv (exit 1).
  ignore(
    command(
      [
        "batch", payments, dir, "--retry-from", recovery_fail_report, "--json", "--out",
        retry_report_2,
      ],
      1,
    ),
  )
  let (s8_fail, e8_fail) = parse_summary(read_utf8_file(retry_report_2))
  assert_eq(s8_fail.scan_errors, 0)
  assert_true(s8_fail.scan_complete)
  assert_eq(s8_fail.incompatible, 1)
  assert_true(e8_fail.is_empty())

  // Repair restricted/hidden-bad.csv and retry from retry_report_2 -> exit 0, clearly marked subset retry.
  ignore(
    write_nested_bytes(
      dir,
      "restricted/hidden-bad.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP9,99,2026-12-01\n"),
    ),
  )
  let s8_pass = command(
      ["batch", payments, dir, "--retry-from", retry_report_2],
      0,
    ).stdout
  assert_true(s8_pass.contains("Batch retry PASSED (failed subset only"))

  remove_dir_recursive(empty_dir)
  remove_dir_recursive(all_fail_dir)
  remove_dir_recursive(dir)
}

///|
test "diff CLI blocks allow_extra alias ambiguity under --fail-on-review and passes provably safe diffs" {
  let old_loose_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":true}],"allow_extra":true,"enforce_order":false}
  let new_loose_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":["order_id"],"required":true}],"allow_extra":true,"enforce_order":false}
  let old_loose = fixture("diff-repro-old.json", old_loose_json)
  let new_loose = fixture("diff-repro-new.json", new_loose_json)
  let csv = fixture("diff-repro.csv", "id,order_id\n1,2\n")

  // Cross-check real CSV against old (pass) and new (fail with ambiguous_column).
  ignore(command(["check", old_loose, csv], 0))
  let bad_check = command(["check", new_loose, csv], 1)
  assert_true(bad_check.stdout.contains("ambiguous_column"))

  // Diff must classify as ManualReview (NOT Compatible), and --fail-on-review must exit 1.
  let diff_json_out = command(["diff", old_loose, new_loose, "--json"], 0).stdout
  let diff_val : @drift.ContractDiff = @json.from_json(
    @json.parse(diff_json_out, reject_duplicate_keys=true),
  )
  assert_eq(diff_val.summary.overall_impact, ManualReview)
  assert_true(diff_val.needs_review())
  ignore(command(["diff", old_loose, new_loose, "--fail-on-review"], 1))
  ignore(
    command(["diff", old_loose, new_loose, "--direction", "downstream"], 1),
  )

  // When allow_extra=false, adding an alias is provably Compatible even with --fail-on-review.
  let old_closed_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":true}],"allow_extra":false,"enforce_order":false}
  let new_closed_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":["order_id"],"required":true}],"allow_extra":false,"enforce_order":false}
  let old_closed = fixture("diff-closed-old.json", old_closed_json)
  let new_closed = fixture("diff-closed-new.json", new_closed_json)
  let closed_out = command(
      ["diff", old_closed, new_closed, "--fail-on-review", "--json"],
      0,
    ).stdout
  let closed_diff : @drift.ContractDiff = @json.from_json(
    @json.parse(closed_out, reject_duplicate_keys=true),
  )
  assert_eq(closed_diff.summary.overall_impact, Compatible)
}

///|
test "batch CLI enforces empty-task protection and retry report integrity, binding, and privacy" {
  let dir = create_batch_dir("exportdrift-empty-retry-")
  errdefer remove_dir_recursive(dir)
  ignore(write_nested_bytes(dir, "readme.txt", @utf8.encode("not a csv\n")))

  // 1. no_matching_files: lenient passes with reason; --fail-on-empty and --strict exit 1.
  let no_ext_lenient = command(["batch", payments, dir, "--json"], 0).stdout
  assert_true(
    no_ext_lenient.contains("\"empty_reason\": \"no_matching_files\""),
  )
  let no_ext_fail = command(
      ["batch", payments, dir, "--fail-on-empty", "--json"],
      1,
    ).stdout
  assert_true(no_ext_fail.contains("\"empty_failed\": true"))
  ignore(command(["batch", payments, dir, "--strict"], 1))

  // 2. all_filtered_out: CSV exists, filter excludes all -> --fail-on-empty and --strict exit 1.
  ignore(
    write_nested_bytes(
      dir,
      "ok.csv",
      @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
    ),
  )
  let filtered_out = command(
      ["batch", payments, dir, "--name", "nope-*", "--strict", "--json"],
      1,
    ).stdout
  assert_true(filtered_out.contains("\"empty_reason\": \"all_filtered_out\""))
  assert_true(filtered_out.contains("\"empty_failed\": true"))

  // 3. Generate a genuine v2 failed report and verify privacy (no absolute host dir path).
  ignore(write_nested_bytes(dir, "bad.csv", @utf8.encode("wrong_col\n1\n")))
  let good_report_path = node_join_path(dir, "v2-failed.json")
  ignore(
    command(["batch", payments, dir, "--json", "--out", good_report_path], 1),
  )
  let good_report_json = read_utf8_file(good_report_path)
  assert_false(good_report_json.contains(dir))
  assert_true(good_report_json.contains("\"report_version\": 2"))

  // 4. Reject contract change during retry (exit 2).
  let other_contract_json =
    #|{"version":1,"delimiter":"comma","columns":[{"name":"id","aliases":[],"required":true}],"allow_extra":false,"enforce_order":false}
  let other_contract = fixture("other-contract.json", other_contract_json)
  let contract_changed = command(
    ["batch", other_contract, dir, "--retry-from", good_report_path],
    2,
  )
  assert_true(contract_changed.stderr.contains("contract changed"))

  // 5. Reject policy change during retry (exit 2).
  let policy_changed = command(
    ["batch", payments, dir, "--retry-from", good_report_path, "--strict"],
    2,
  )
  assert_true(policy_changed.stderr.contains("policy changed"))

  // 6. Reject cancelled / tampered / zero-failure / path-escaping / duplicate-path historical reports.
  let cancelled_json =
    #|{"report_version":1,"summary":{"total_discovered":2,"total_selected":2,"processed":0,"compatible":0,"incompatible":0,"parse_errors":0,"read_errors":0,"complete":false,"cancelled":true},"results":[]}
  let cancelled_report = write_nested_bytes(
    dir,
    "cancelled.json",
    @utf8.encode(cancelled_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", cancelled_report], 2).stderr.contains(
      "cancelled",
    ),
  )

  let zero_fail_json =
    #|{"report_version":1,"summary":{"total_discovered":1,"total_selected":1,"processed":1,"compatible":1,"incompatible":0,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"ok.csv","status":"Compatible"}]}
  let zero_fail_report = write_nested_bytes(
    dir,
    "all-ok-report.json",
    @utf8.encode(zero_fail_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", zero_fail_report], 2).stderr.contains(
      "no failed files",
    ),
  )

  let escape_json =
    #|{"report_version":1,"summary":{"total_discovered":1,"total_selected":1,"processed":1,"compatible":0,"incompatible":1,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"../secret.csv","status":"Incompatible"}]}
  let escape_report = write_nested_bytes(
    dir,
    "escape-report.json",
    @utf8.encode(escape_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", escape_report], 2).stderr.contains(
      "escape",
    ),
  )

  let tampered_json =
    #|{"report_version":1,"summary":{"total_discovered":1,"total_selected":1,"processed":1,"compatible":1,"incompatible":0,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"bad.csv","status":"Incompatible"}]}
  let tampered_report = write_nested_bytes(
    dir,
    "tampered-report.json",
    @utf8.encode(tampered_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", tampered_report], 2).stderr.contains(
      "do not match",
    ),
  )

  // 7. Legacy v1 report works in lenient mode, rejected under --strict.
  let legacy_v1_json =
    #|{"summary":{"total_discovered":2,"total_selected":2,"processed":2,"compatible":1,"incompatible":1,"parse_errors":0,"read_errors":0,"complete":true,"cancelled":false},"results":[{"path":"ok.csv","status":"Compatible"},{"path":"bad.csv","status":"Incompatible"}]}
  let legacy_v1 = write_nested_bytes(
    dir,
    "legacy-v1.json",
    @utf8.encode(legacy_v1_json),
  )
  assert_true(
    command(["batch", payments, dir, "--retry-from", legacy_v1, "--strict"], 2).stderr.contains(
      "legacy batch report",
    ),
  )
  ignore(command(["batch", payments, dir, "--retry-from", legacy_v1], 1))
  remove_dir_recursive(dir)
}

///|
test "CLI validates missing values, flag swallowing, duplicates, conflicts, and hyphenated values across all 5 subcommands" {
  let dir = create_batch_dir("exportdrift-cli-args-")
  errdefer remove_dir_recursive(dir)
  let ok_csv = write_nested_bytes(
    dir,
    "ok.csv",
    @utf8.encode("transaction_id,amount,settled_at\nP1,10,2026-12-01\n"),
  )
  let hyphen_csv = write_nested_bytes(
    dir,
    "-hyphen.csv",
    @utf8.encode("transaction_id,amount,settled_at\nP2,20,2026-12-01\n"),
  )
  let never_out = node_join_path(dir, "must-not-exist.csv")

  // 1. Exact reproduction: --name missing value must NOT swallow --strict!
  let swallowed = command(
    ["batch", payments, dir, "--name", "--strict", "--json"],
    2,
  )
  assert_true(swallowed.stderr.contains("missing value for --name"))
  assert_true(swallowed.stderr.contains("--strict"))

  // 2. Missing/empty/swallowed values across all subcommands.
  ignore(command(["check", payments, ok_csv, "--min-matched", "--json"], 2))
  ignore(command(["check", payments, ok_csv, "--min-matched", ""], 2))
  ignore(command(["check", payments, ok_csv, "--min-match-ratio", "-0.5"], 2))
  ignore(command(["batch", payments, dir, "--out", "--json"], 2))
  ignore(command(["batch", payments, dir, "--ext", ""], 2))
  ignore(command(["diff", payments, payments, "--direction", "--json"], 2))
  ignore(command(["diff", payments, payments, "--out", ""], 2))
  ignore(command(["normalize", payments, ok_csv, "--out", "--json"], 2))
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--extra", "--strict"],
      2,
    ),
  )
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--default", "=val"],
      2,
    ),
  )
  // No output file may ever be created when argument parsing fails.
  assert_false(path_exists(never_out))

  // 3. Duplicate non-repeatable options and inline values on boolean flags.
  ignore(command(["check", payments, ok_csv, "--strict", "--strict"], 2))
  ignore(command(["check", payments, ok_csv, "--json=true"], 2))
  ignore(
    command(["batch", payments, dir, "--fail-on-empty", "--fail-on-empty"], 2),
  )
  ignore(
    command(
      [
        "diff", payments, payments, "--direction", "existing", "--direction", "downstream",
      ],
      2,
    ),
  )
  ignore(
    command(
      [
        "normalize", payments, ok_csv, "--out", never_out, "--default", "note=a",
        "--default", "note=b",
      ],
      2,
    ),
  )
  assert_false(path_exists(never_out))

  // 4. Mutually exclusive options conflict cleanly with exit 2.
  let conflict_zero = command(
    ["check", payments, ok_csv, "--no-zero-matches", "--allow-zero-matches"],
    2,
  )
  assert_true(conflict_zero.stderr.contains("conflicting options"))

  let conflict_retry = command(
    ["batch", payments, dir, "--retry-from", "report.json", "--name", "*.csv"],
    2,
  )
  assert_true(conflict_retry.stderr.contains("conflicting options"))

  // 5. Snapshot rejects unknown flags and empty paths, supports `--` for hyphenated filenames.
  ignore(command(["snapshot", "--json", ok_csv], 2))
  ignore(command(["snapshot", ""], 2))
  let snap_hyphen = command(["snapshot", "--", hyphen_csv], 0)
  assert_true(snap_hyphen.stdout.contains("\"transaction_id\""))

  // 6. `--opt=value` handles hyphen-prefixed patterns cleanly and repeatable filters still work.
  let hyphen_batch = command(
    ["batch", payments, dir, "--name=-*.csv", "--ext", ".csv", "--json"],
    0,
  )
  assert_true(hyphen_batch.stdout.contains("-hyphen.csv"))
  assert_true(hyphen_batch.stdout.contains("\"compatible\": 1"))

  // 7. `--` handles hyphen-prefixed positional filenames in check & normalize.
  ignore(command(["check", "--strict", "--", payments, hyphen_csv], 0))
  let norm_out = node_join_path(dir, "norm-ok.csv")
  ignore(
    command(
      [
        "normalize",
        "--out=" + norm_out,
        "--default=note=-N/A",
        "--",
        payments,
        hyphen_csv,
      ],
      0,
    ),
  )
  assert_true(read_utf8_file(norm_out).contains(",-N/A\n"))

  // 8. Additional option validation edges: numeric overflow, invalid enums, missing --out,
  //    empty positional paths, CRLF+BOM normalize, --ext *, --exclude-name, and --progress.
  ignore(
    command(["check", payments, ok_csv, "--min-matched", "999999999999"], 2),
  )
  ignore(command(["check", payments, ok_csv, "--min-matched", "abc"], 2))
  ignore(command(["check", payments, ok_csv, "--min-match-ratio", "abc"], 2))
  ignore(command(["check", payments, ok_csv, "--min-match-ratio", "1.5"], 2))
  ignore(command(["check", "", ok_csv], 2))
  ignore(command(["batch", "", dir], 2))
  ignore(command(["diff", "", payments], 2))
  ignore(command(["diff", payments, payments, "--unknown"], 2))
  ignore(command(["normalize", payments, ok_csv], 2))
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--line-ending", "cr"],
      2,
    ),
  )
  ignore(
    command(
      ["normalize", payments, ok_csv, "--out", never_out, "--extra", "merge"],
      2,
    ),
  )
  ignore(
    command(
      [
        "normalize", payments, ok_csv, "--out", never_out, "--default", "noequals",
      ],
      2,
    ),
  )
  ignore(command(["snapshot", ok_csv, "comma", "extra"], 2))
  assert_false(path_exists(never_out))

  // Valid --ext *, --exclude-name, --line-ending crlf --bom, and --progress paths.
  let crlf_out = node_join_path(dir, "crlf-bom.csv")
  ignore(
    command(
      [
        "normalize", payments, ok_csv, "--out", crlf_out, "--line-ending", "crlf",
        "--bom",
      ],
      0,
    ),
  )
  assert_true(read_utf8_file(crlf_out).has_prefix("\u{feff}transaction_id"))
  let all_ext = command(
    [
      "batch", payments, dir, "--ext", "*", "--exclude-name", "norm-*", "--exclude-name",
      "crlf-*", "--json",
    ],
    0,
  )
  assert_true(all_ext.stdout.contains("\"compatible\": 2"))
  let prog_argv = ToJson::to_json([
    "batch", payments, dir, "--name", "ok.csv", "--progress",
  ]).stringify()
  let prog_out = capture_in_process(() => execute(prog_argv), (
    status,
    stdout,
    stderr,
  ) => { status, stdout, stderr, })
  assert_eq(prog_out.status, 0)
  assert_true(prog_out.stderr.contains("[1/1] compatible ok.csv"))

  remove_dir_recursive(dir)
}

///|
test "option tokens cannot substitute for missing input or output paths" {
  for
    args in [
      ["snapshot", "--help"],
      ["check", payments, "--json"],
      ["scan", payments, "--failures-only"],
      ["diff", payments, "--json"],
      ["normalize", "missing.json", baseline, "--json"],
      ["normalize", "missing.json", baseline, "-h"],
      ["normalize", "missing.json", baseline, ""],
    ] {
    ignore(command(args, 2))
  }
  let named = fixture("--json", "transaction_id,amount,settled_at")
  assert_true(check_json(payments, named, 0).compatible)
}

///|
extern "js" fn fixture_contents(path : String) -> String? =
  #| path => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   return fs.existsSync(path) ? fs.readFileSync(path, "utf8") : undefined;
  #| }

///|
#derive(FromJson)
priv struct ScanEntry {
  path : String
  status : String
  report : Json
  error : Json
}

///|
#derive(FromJson)
priv struct ScanSummary {
  total : Int32
  compatible : Int32
  drift : Int32
  errors : Int32
}

///|
#derive(FromJson)
priv struct ScanOutput {
  files : Array[ScanEntry]
  summary : ScanSummary
}

///|
test "scan isolates malformed files, recurses, and sorts by relative path" {
  let root = create_workspace()
  let valid = "transaction_id,amount,settled_at\n"
  ignore(write_fixture(root, "nested/末尾.CSV", @utf8.encode(valid)))
  ignore(write_fixture(root, "a.csv", b"\"bad"))
  ignore(write_fixture(root, "ignore.csv.txt", b"broken"))
  ignore(write_fixture(root, "b.csv", b"amount\n"))
  ignore(write_fixture(root, "nested/c.csv", b"\xff"))
  let output = invoke_command(["scan", payments, root, "--json"], 2)
  assert_eq(output.stderr, "")
  let scan : ScanOutput = @json.from_json(
    @json.parse(output.stdout, reject_duplicate_keys=true),
  )
  assert_eq(scan.files.map(f => f.path), [
    "a.csv", "b.csv", "nested/c.csv", "nested/末尾.CSV",
  ])
  assert_eq(scan.files.map(f => f.status), [
    "error", "drift", "error", "compatible",
  ])
  assert_true(
    scan.files[0].error is String(message) && message.contains("unclosed quote"),
  )
  assert_true(scan.files[0].report is Null)
  assert_true(
    scan.files[0].error is String(detail) && detail.has_prefix("CSV \"a.csv\":"),
  )
  assert_true(
    scan.files[2].error is String(reason) &&
    reason == "CSV \"nested/c.csv\": invalid UTF-8",
  )
  assert_true(scan.files[1].report is { "compatible": false, .. })
  assert_true(scan.files[3].report is { "compatible": true, .. })
  assert_true(scan.files[3].error is Null)
  let counts = scan.summary
  assert_eq([counts.total, counts.compatible, counts.drift, counts.errors], [
    4, 1, 1, 2,
  ])
  let human = invoke_command(["scan", payments, root], 2)
  assert_true(human.stdout.contains("nested/末尾.CSV"))
  assert_true(human.stderr.contains("invalid UTF-8"))
}

///|
test "failures-only scan filters output without changing totals or exit status" {
  let root = create_workspace()
  let valid = b"transaction_id,amount,settled_at\n"
  ignore(write_fixture(root, "a.csv", valid))
  let args = ["scan", payments, root, "--json", "--failures-only"]
  let clean = command(args, 0)
  assert_true(
    @json.parse(clean.stdout)
    is { "files": [], "summary": { "total": 1, "compatible": 1, .. }, .. },
  )
  ignore(write_fixture(root, "b.csv", b"id"))
  ignore(write_fixture(root, "nested/d.csv", valid))
  let human = command(["scan", payments, root, "--failures-only"], 1)
  assert_false(human.stdout.contains("a.csv"))
  assert_true(human.stdout.contains("b.csv"))
  ignore(write_fixture(root, "nested/c.csv", b"\xff"))
  let partial = invoke_command(
    ["scan", payments, root, "--failures-only", "--json"],
    2,
  )
  let scan : ScanOutput = @json.from_json(@json.parse(partial.stdout))
  assert_eq(scan.files.map(f => f.path), ["b.csv", "nested/c.csv"])
  assert_eq(scan.files.map(f => f.status), ["drift", "error"])
  let s = scan.summary
  assert_eq([s.total, s.compatible, s.drift, s.errors], [4, 2, 1, 1])
}

///|
test "scan recognizes empty directories, pure drift, success and root errors" {
  let root = create_workspace()
  assert_true(command(["scan", payments, root], 0).stdout.contains("Total 0"))
  let path = write_fixture(
    root, "export.csv", b"transaction_id,amount,settled_at",
  )
  assert_true(
    command(["scan", payments, root], 0).stdout.contains("compatible 1"),
  )
  ignore(write_fixture(root, "bad.csv", b"id"))
  assert_true(command(["scan", payments, root], 1).stdout.contains("drift 1"))
  ignore(command(["scan", payments, path, "--json"], 2))
  ignore(command(["scan", path, root, "--json"], 2))
}

///|
test "diff reports both directions but exits for backward incompatibility" {
  for flag in ["--fail-on-review", "--both"] {
    ignore(command(["diff", payments, payments, "--both", flag], 2))
  }
  ignore(
    command(
      ["diff", payments, payments, "--direction", "existing", "--both"],
      2,
    ),
  )
  let strict = fixture("strict.json", snapshot(baseline).to_json().stringify())
  let forward = command(["diff", strict, payments, "--both", "--json"], 0)
  let json = @json.parse(forward.stdout)
  assert_true(
    json is { "backward_compatible": true, "forward_compatible": false, .. },
  )
  let reverse = command(["diff", payments, strict, "--both"], 1)
  assert_true(reverse.stdout.contains("alias_removed"))
  assert_true(reverse.stdout.contains("Backward compatible: false"))
  let identical = command(["diff", payments, payments, "--both", "--json"], 0)
  assert_true(@json.parse(identical.stdout) is { "changes": [], .. })
  let invalid = fixture("v2.json", "{\"version\":2}")
  let error = command(["diff", payments, invalid, "--json"], 2)
  assert_true(error.stderr.contains("only contract version 1 is supported"))
}

///|
test "both normalization modes protect a literal FEFF at the start of the canonical name" {
  let schema = fixture(
    "literal-bom.json",
    (
      #|{"version":1,"delimiter":"comma","columns":[{"name":"\ufeffid","aliases":["key"],"required":true}],"allow_extra":false,"enforce_order":false}
    ),
  )
  let input = fixture("literal-bom.csv", "key\n001\n")
  for mode in ["full", "reorder"] {
    let output = workspace + "/literal-" + mode + ".csv"
    let args = ["normalize", schema, input]
    if mode == "full" {
      args.push("--out")
    }
    args.push(output)
    ignore(command(args, 0))
    let report = check_json(schema, output, 0)
    assert_eq(report.mapping[0].observed, "\u{feff}id")
  }
}

///|
test "normalize publishes one complete file and never replaces an existing path" {
  let source = "examples/payments-renamed.csv"
  let destination = workspace + "/normalized.csv"
  let args = ["normalize", payments, source, destination]
  assert_eq(command(args, 0).stdout, "")
  let expected = "transaction_id,amount,settled_at,Currency\r\npay-001,42.50,2026-12-01,CNY\r\n"
  assert_eq(fixture_contents(destination), Some(expected))
  assert_true(check_json(payments, destination, 0).compatible)
  assert_true(command(args, 2).stderr.contains("already exists"))
  assert_eq(fixture_contents(destination), Some(expected))
  let own = fixture("same.csv", "transaction_id,amount,settled_at")
  ignore(command(["normalize", payments, own, own], 2))
  assert_eq(fixture_contents(own), Some("transaction_id,amount,settled_at"))
  let malformed = fixture(
    "late-invalid.csv", "transaction_id,amount,settled_at\n1,2",
  )
  let conflict = command(["normalize", payments, malformed, destination], 2)
  assert_true(conflict.stderr.contains("already exists"))
  assert_eq(fixture_contents(destination), Some(expected))
}

///|
test "streaming CLI handles split UTF-8 and discards temporary output on late errors" {
  let root = create_workspace()
  let prefix = "amount,transaction_id,settled_at\r\n"
  let padding = "x".repeat(65535 - prefix.length() - 3)
  let row = "1,\"\{padding}🧾\r\nz\",today\r\n"
  let input = write_fixture(
    root,
    "large.csv",
    @utf8.encode(prefix + row + "2,B,today"),
  )
  let destination = root + "/out.csv"
  ignore(command(["normalize", payments, input, destination], 0))
  assert_eq(
    fixture_contents(destination),
    Some(
      "transaction_id,amount,settled_at\r\n\"\{padding}🧾\r\nz\",1,today\r\nB,2,today\r\n",
    ),
  )
  let failed = root + "/failed.csv"
  let bad = write_fixture(root, "late.csv", @utf8.encode(prefix + row + "2,B"))
  assert_true(
    command(["normalize", payments, bad, failed], 2).stderr.contains("record 3"),
  )
  let truncated = write_fixture(
    root,
    "tail.csv",
    @utf8.encode(prefix + row) + b"\xf0\x9f",
  )
  assert_true(
    command(["normalize", payments, truncated, failed], 2).stderr.contains(
      "invalid UTF-8",
    ),
  )
  assert_true(fixture_contents(failed) is None)
  assert_false(has_temp_output(root))
}

///|
extern "js" fn has_temp_output(dir : String) -> Bool =
  #| dir => process.getBuiltinModule("node:fs").readdirSync(dir).some(name => name.includes(".exportdrift-stage-"))

///|
test "normalize enforces byte limits before and after expanding aliases" {
  let destination = workspace + "/oversized-output.csv"
  let name = "🧾".repeat(16384) + "x"
  let schema = fixture(
    "long-name.json",
    "{\"version\":1,\"delimiter\":\"comma\",\"allow_extra\":false,\"enforce_order\":true,\"columns\":[{\"name\":\"\{name}\",\"required\":true,\"aliases\":[\"x\"]}]}",
  )
  let small = fixture("tiny.csv", "x\n1")
  let large = fixture("big-header.csv", name)
  let expanded = command(["normalize", schema, small, destination], 2)
  assert_true(expanded.stderr.has_prefix("Output "))
  assert_true(expanded.stderr.contains("65536 bytes"))
  let original = command(["normalize", schema, large, destination], 2)
  assert_true(original.stderr.has_prefix("CSV "))
  assert_true(original.stderr.contains("65536 bytes"))
  let huge = temporary_file(
    "big-body.csv",
    b"transaction_id,amount,settled_at\n" +
    Bytes::make(16 * 1024 * 1024 + 1, 0x31),
  )
  assert_true(
    command(["normalize", payments, huge, destination], 2).stderr.contains(
      "record 2: exceeds 16777216 bytes",
    ),
  )
  assert_true(fixture_contents(destination) is None)
}

///|
test "normalize blocks malformed records and ambiguous headers without creating output" {
  let destination = workspace + "/rejected.csv"
  let broken = "examples/payments-broken.csv"
  assert_true(
    command(["normalize", payments, broken, destination], 1).stdout.contains(
      "ambiguous_column",
    ),
  )
  assert_true(fixture_contents(destination) is None)
  let bad = fixture(
    "bad-row.csv", "transaction_id,amount,settled_at\nA,10,x\nB,11",
  )
  assert_true(
    command(["normalize", payments, bad, destination], 2).stderr.contains(
      "record 3",
    ),
  )
  let bytes = temporary_file(
    "body-encoding.csv", b"transaction_id,amount,settled_at\n\xff",
  )
  ignore(command(["normalize", payments, bytes, destination], 2))
  assert_true(fixture_contents(destination) is None)
}

///|
test "normalize --out enforces record limit and usage documents dual-track semantics" {
  let help = command(["--help"], 0).stdout
  assert_true(help.contains("hard links"))
  assert_true(help.contains("forward-only exits 0"))
  assert_true(help.contains("scan read/parse error"))
  let bad_scan = command(["scan", "-c.json", "examples"], 2)
  assert_true(bad_scan.stderr.contains("Invalid arguments for scan"))
  let destination = workspace + "/out-limit.csv"
  let huge = temporary_file(
    "big-body-out.csv",
    b"transaction_id,amount,settled_at\n" +
    Bytes::make(16 * 1024 * 1024 + 1, 0x31),
  )
  let failed = command(["normalize", payments, huge, "--out", destination], 2)
  assert_true(failed.stderr.contains("exceeds 16777216 bytes"))
  assert_true(fixture_contents(destination) is None)
}
