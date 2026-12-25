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
extern "js" fn count_stage_files(dir : String) -> Int32 =
  #| (dir) => process.getBuiltinModule("node:fs").readdirSync(dir).filter(n => n.includes(".exportdrift-stage-")).length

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
// rules_json format: [{"target": "<abs path>", "op": "eacces" | "delete_on_enter" | "stat_denied"}]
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
  #|   const origStat = fs.statSync;
  #|   try {
  #|     fs.statSync = (target, options) => {
  #|       if (rules.some(r => r.op === "stat_denied" && r.target === path.resolve(String(target)))) {
  #|         const error = new Error("EPERM: operation not permitted, stat '" + target + "'");
  #|         error.code = "EPERM";
  #|         throw error;
  #|       }
  #|       return origStat(target, options);
  #|     };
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
  #|     fs.statSync = origStat;
  #|     fs.readdirSync = origReaddir;
  #|   }
  #| }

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
extern "js" fn has_temp_output(dir : String) -> Bool =
  #| dir => process.getBuiltinModule("node:fs").readdirSync(dir).some(name => name.includes(".exportdrift-stage-"))
