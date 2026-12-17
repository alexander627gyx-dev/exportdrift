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
fn command(args : Array[String], expected : Int32) -> Output raise {
  let argv = ToJson::to_json(args).stringify()
  let output = capture(argv, () => execute(argv), (status, stdout, stderr) => {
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
extern "js" fn create_workspace() -> String =
  #| () => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const join = process.getBuiltinModule("node:path").join;
  #|   const dir = fs.mkdtempSync(join(process.getBuiltinModule("node:os").tmpdir(), "exportdrift-"));
  #|   process.once("exit", () => {
  #|     for (const name of fs.readdirSync(dir)) fs.unlinkSync(join(dir, name));
  #|     fs.rmdirSync(dir);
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
