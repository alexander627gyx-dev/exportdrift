///|
#external
priv type IoResult

///|
extern "js" fn IoResult::text(result : IoResult) -> String =
  #| (result) => result.text

///|
extern "js" fn IoResult::eof(result : IoResult) -> Bool =
  #| (result) => result.eof

///|
extern "js" fn IoResult::error(result : IoResult) -> String =
  #| (result) => result.error

///|
suberror CliError {
  CliError(String)
}

///|
extern "js" fn node_args() -> String =
  #| () => JSON.stringify(process.argv.slice(2))

///|
// JSON quoting leaves C1 controls, Unicode line breaks and bidi controls intact.
// Escape them only in diagnostics, preserving the original names in JSON output.
extern "js" fn terminal_text(text : String) -> String =
  #| text => text.replace(/[\u007f-\u009f\u2028\u2029\p{Bidi_Control}]/gu,
  #|   ch => "\\u" + ch.charCodeAt(0).toString(16).padStart(4, "0"))

///|
extern "js" fn write_stderr(text : String) -> Unit =
  #| (text) => { process.stderr.write(text + "\n"); }

///|
fn stderr(text : String) -> Unit {
  write_stderr(terminal_text(text))
}

///|
// Preserve the error kind and trailing location without echoing megabytes
// of input. Keep the file path outside the abbreviated detail.
fn diagnostic_detail(message : String) -> String {
  if message.length() > 512 &&
    message.offset_of_nth_char(384) is Some(head) &&
    message.offset_of_nth_char(-128) is Some(tail) &&
    head < tail {
    "\{message[:head]} [truncated] \{message[tail:]}"
  } else {
    message
  }
}

///|
extern "js" fn exit_with(code : Int32) -> Unit =
  #| (code) => { process.exitCode = code; }

///|
// Latin-1 preserves byte offsets while the library scans CSV boundaries.
// Contracts decode only after reaching EOF within the byte limit.
extern "js" fn node_read_prefix(
  path : String,
  limit : Int32,
  utf8 : Bool,
  header_finished : (String) -> Bool,
) -> IoResult =
  #| (path, limit, utf8, headerFinished) => {
  #|   try {
  #|     if (typeof process.getBuiltinModule !== "function") {
  #|       throw Error("ExportDrift requires Node.js 22.4 or newer");
  #|     }
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0);
  #|     const fd = fs.openSync(path, flags);
  #|     try {
  #|       const stat = fs.fstatSync(fd);
  #|       if (!stat.isFile()) throw Error("expected a regular file");
  #|       // File size is only an allocation hint. Read a sentinel byte to
  #|       // distinguish EOF from a growing file or an over-limit input.
  #|       let data = Buffer.alloc(Math.min(stat.size, limit) + 1);
  #|       const lf = 0x0a;
  #|       const cr = 0x0d;
  #|       let size = 0;
  #|       let scanned = 0;
  #|       let eof = false;
  #|       while (size <= limit) {
  #|         if (size === data.length) {
  #|           const grown = Buffer.alloc(Math.min(limit + 1, Math.max(4096, size * 2)));
  #|           data.copy(grown);
  #|           data = grown;
  #|         }
  #|         const nextEnd = utf8 ? data.length : Math.min(Math.max(4096, size * 2), data.length);
  #|         const received = fs.readSync(fd, data, size, nextEnd - size, null);
  #|         if (received === 0) {
  #|           eof = true;
  #|           break;
  #|         }
  #|         size += received;
  #|         if (!utf8 && size <= limit) {
  #|           // Even a short read may already contain the entire header.
  #|           const chunk = data.subarray(size - received, size);
  #|           const lastBreak = Math.max(chunk.lastIndexOf(lf), chunk.lastIndexOf(cr));
  #|           if (lastBreak >= 0) {
  #|             // End at an ASCII line break so we never split a UTF-8
  #|             // scalar (or a BOM) when inspecting a candidate boundary.
  #|             const end = size - received + lastBreak + 1;
  #|             const part = data.toString("latin1", scanned, end);
  #|             if (headerFinished(part)) {
  #|               return { text: scanned ? data.toString("latin1", 0, end) : part, eof: false, error: "" };
  #|             }
  #|             scanned = end;
  #|           }
  #|         }
  #|       }
  #|       if (!utf8) {
  #|         // Only a record terminator may be inspected beyond the header limit.
  #|         if (size > limit && data[limit] !== lf && data[limit] !== cr) size = limit;
  #|         return { text: data.toString("latin1", 0, size), eof, error: "" };
  #|       }
  #|       if (!eof) return { text: "", eof, error: "" };
  #|       try {
  #|         const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(data.subarray(0, size));
  #|         return { text, eof, error: "" };
  #|       } catch {
  #|         return { text: "", eof, error: "invalid UTF-8" };
  #|       }
  #|     } finally {
  #|       fs.closeSync(fd);
  #|     }
  #|   } catch (error) {
  #|     // The caller supplies the display path. Node's message may include
  #|     // an absolute filename, even for a relative directory report.
  #|     if (error.code && error.path !== undefined) {
  #|       const reason = error.syscall ? error.code + " (" + error.syscall + ")" : error.code;
  #|       return { text: "", eof: false, error: reason };
  #|     }
  #|     const message = String(error.message).replace(/[\u0000-\u001f]/g, ch => JSON.stringify(ch).slice(1, -1));
  #|     return { text: "", eof: false, error: message };
  #|   }
  #| }

///|
extern "js" fn node_decode_header(text : String, partial : Bool) -> IoResult =
  #| (text, partial) => {
  #|   try {
  #|     const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
  #|     return {
  #|       text: decoder.decode(Buffer.from(text, "latin1"), { stream: partial }),
  #|       eof: true, error: ""
  #|     };
  #|   } catch {
  #|     return { text: "", eof: true, error: "invalid UTF-8" };
  #|   }
  #| }

///|
fn unpack(result : IoResult) -> IoResult raise CliError {
  let error = result.error()
  if !error.is_empty() {
    raise CliError(error)
  }
  result
}

///|
fn utf8_scalar_end(bytes : String, position : Int32) -> Int32 {
  let lead = bytes[position - 1]
  let extra = if lead >= 0xF5 {
    0
  } else if lead >= 0xF0 {
    3
  } else if lead >= 0xE0 {
    2
  } else if lead >= 0xC2 {
    1
  } else {
    0
  }
  position + extra
}

///|
fn header_character_position(
  bytes : String,
  position : Int32,
  eof~ : Bool,
) -> Int32 raise CliError {
  // Include the offending scalar so invalid UTF-8 there takes precedence.
  let end = utf8_scalar_end(bytes, position)
  // At the byte cap, validate the available bytes of a split scalar too.
  // Streaming decode buffers a valid partial scalar but rejects malformed ones.
  let partial = end > bytes.length() && !eof
  let decoded = unpack(
    node_decode_header(bytes.clamped_view(end~).to_owned(), partial),
  )
  decoded.text().char_length() + (if partial { 1 } else { 0 })
}

///|
fn header_error_message(
  error : @drift.HeaderError,
  bytes : String,
  eof~ : Bool,
) -> String raise CliError {
  match error {
    @drift.UnexpectedQuote(position) =>
      "unexpected quote at position \{header_character_position(bytes, position, eof~)}"
    @drift.TextAfterQuote(position) =>
      "unexpected text after a closing quote at position \{header_character_position(bytes, position, eof~)}"
    @drift.NulInHeader(position) =>
      "NUL in the CSV header at position \{header_character_position(bytes, position, eof~)}"
    @drift.UnclosedQuote => {
      // The open quoted field makes all bytes up to EOF part of the header.
      ignore(unpack(node_decode_header(bytes, false)))
      error.description()
    }
    _ => error.description()
  }
}

///|
fn csv_bom_length(bytes : String) -> Int32 {
  if bytes.has_prefix("\u{00ef}\u{00bb}\u{00bf}") {
    3
  } else {
    0
  }
}

///|
fn read_header(
  path : String,
  delimiter : @drift.Delimiter,
  display_path? : String,
) -> Array[String] raise CliError {
  match read_header_classified(path, delimiter) {
    Header(fields) => fields
    Csv(text) =>
      @drift.parse_header(text, delimiter) catch {
        err => raise CliError(err.description())
      }
    ReadFailure(message) | ParseFailure(message) =>
      raise CliError(
        "CSV \{Json(display_path.unwrap_or(path)).stringify()}: \{message}",
      )
  }
}

///|
fn read_header_classified(
  path : String,
  delimiter : @drift.Delimiter,
) -> @drift.BatchInput {
  let max_bytes = 65536
  let scanner = @drift.HeaderScanner::new(delimiter)
  let mut completed : Int32? = None
  let mut scanned = 0
  let prefix = node_read_prefix(path, max_bytes, false, bytes => {
    let skipped = if scanned == 0 { csv_bom_length(bytes) } else { 0 }
    let raw = bytes[skipped:].to_owned()
    try {
      completed = scanner.feed(raw)
      scanned += bytes.length()
      completed is Some(_)
    } catch {
      _ => true
    }
  })
  let io_err = prefix.error()
  if !io_err.is_empty() {
    return ReadFailure(io_err)
  }
  let text = prefix.text()
  let skipped = csv_bom_length(text)
  let length = if completed is Some(n) {
    n
  } else {
    let tail = text[scanned.max(skipped):].to_owned()
    let eof = prefix.eof()
    let result = scanner.feed(tail, eof~) catch {
      error => {
        let raw = text[skipped:].to_owned()
        let msg = header_error_message(error, raw, eof~) catch {
          CliError(read_err) => return ReadFailure(read_err)
        }
        return ParseFailure(msg)
      }
    }
    match result {
      Some(n) => n
      None => return ReadFailure("CSV header exceeds 65536 bytes")
    }
  }
  if length + skipped > max_bytes {
    return ReadFailure("CSV header exceeds 65536 bytes")
  }
  let bytes = text[:length + skipped].to_owned()
  let decoded = node_decode_header(bytes, false)
  let decode_err = decoded.error()
  if !decode_err.is_empty() {
    return ReadFailure(decode_err)
  }
  let parsed : Result[Array[String], @drift.HeaderError] = Ok(
    @drift.parse_header(decoded.text(), delimiter),
  ) catch {
    error => Err(error)
  }
  match parsed {
    Ok(header) => Header(header)
    Err(error) => ParseFailure(error.description())
  }
}

///|
extern "js" fn node_scan_directory(
  root : String,
  sub_dirs_json : String,
  csv_only : Bool,
) -> String =
  #| (root, subDirsJson, csvOnly) => {
  #|   const sanitize = (msg) => {
  #|     let text = String(msg).replace(/[\u0000-\u001f]/g, ch => JSON.stringify(ch).slice(1, -1));
  #|     if (root && root.length > 0) {
  #|       text = text.split(root).join("<root>");
  #|       const fwd = root.replace(/\\/g, "/");
  #|       if (fwd !== root) text = text.split(fwd).join("<root>");
  #|     }
  #|     return text;
  #|   };
  #|   try {
  #|     if (typeof process.getBuiltinModule !== "function") {
  #|       throw Error("ExportDrift requires Node.js 22.4 or newer");
  #|     }
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     const path = process.getBuiltinModule("node:path");
  #|     let rootStat;
  #|     try {
  #|       rootStat = fs.statSync(root);
  #|     } catch (error) {
  #|       const code = error && error.code ? error.code : "";
  #|       if (code === "EACCES" || code === "EPERM") {
  #|         return JSON.stringify({
  #|           error: "",
  #|           files: [],
  #|           read_errors: {},
  #|           scan_errors: [{ path: ".", kind: "root_read_error", error: sanitize(error.message) }],
  #|         });
  #|       }
  #|       throw error;
  #|     }
  #|     if (!rootStat.isDirectory()) throw Error("expected a directory");
  #|     const files = [];
  #|     const seenFiles = new Set();
  #|     const readErrors = {};
  #|     const scanErrors = [];
  #|     const seenScanDirs = new Set();
  #|     const recordScanError = (relKey, kind, error) => {
  #|       if (seenScanDirs.has(relKey)) return;
  #|       seenScanDirs.add(relKey);
  #|       scanErrors.push({ path: relKey, kind, error: sanitize(error.message) });
  #|     };
  #|     function walk(absDir, relPrefix) {
  #|       let entries;
  #|       try {
  #|         entries = fs.readdirSync(absDir, { withFileTypes: true });
  #|       } catch (error) {
  #|         const code = error && error.code ? error.code : "";
  #|         const key = relPrefix === "" ? "." : relPrefix;
  #|         const kind = key === "."
  #|           ? "root_read_error"
  #|           : (code === "ENOENT" ? "directory_missing" : "directory_read_error");
  #|         recordScanError(key, kind, error);
  #|         return;
  #|       }
  #|       entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  #|       for (const entry of entries) {
  #|         const rel = relPrefix === "" ? entry.name : relPrefix + "/" + entry.name;
  #|         const full = path.join(absDir, entry.name);
  #|         if (entry.isDirectory()) {
  #|           walk(full, rel);
  #|         } else if (entry.isFile() && (!csvOnly || /\.csv$/i.test(entry.name))) {
  #|           if (!seenFiles.has(rel)) {
  #|             seenFiles.add(rel);
  #|             files.push(rel);
  #|           }
  #|         } else if (!csvOnly && entry.isSymbolicLink()) {
  #|           try {
  #|             const targetStat = fs.statSync(full);
  #|             if (targetStat.isFile() && !seenFiles.has(rel)) {
  #|               seenFiles.add(rel);
  #|               files.push(rel);
  #|             }
  #|           } catch (error) {
  #|             if (!seenFiles.has(rel)) {
  #|               seenFiles.add(rel);
  #|               files.push(rel);
  #|             }
  #|             readErrors[rel] = sanitize(error.message);
  #|           }
  #|         }
  #|       }
  #|     }
  #|     const subDirs = JSON.parse(subDirsJson);
  #|     if (subDirs.length === 0) {
  #|       walk(root, "");
  #|     } else {
  #|       for (const relDir of subDirs) {
  #|         if (relDir === "." || relDir === "") {
  #|           walk(root, "");
  #|         } else {
  #|           const fullSub = path.join(root, ...relDir.split("/"));
  #|           walk(fullSub, relDir);
  #|         }
  #|       }
  #|     }
  #|     files.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  #|     return JSON.stringify({ error: "", files, read_errors: readErrors, scan_errors: scanErrors });
  #|   } catch (error) {
  #|     return JSON.stringify({ error: sanitize(error.message), files: [], read_errors: {}, scan_errors: [] });
  #|   }
  #| }

///|
extern "js" fn node_join_path(root : String, rel : String) -> String =
  #| (root, rel) => {
  #|   const path = process.getBuiltinModule("node:path");
  #|   if (path.isAbsolute(rel)) return rel;
  #|   return path.join(root, ...rel.split("/"));
  #| }

///|
extern "js" fn node_write_new_file(path : String, text : String) -> String =
  #| (targetPath, text) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   const path = process.getBuiltinModule("node:path");
  #|   let stagePath = "";
  #|   const sanitize = (msg) => {
  #|     let out = String(msg).replace(/[\u0000-\u001f]/g, ch => JSON.stringify(ch).slice(1, -1));
  #|     for (const [val, label] of [[stagePath, "<stage>"], [targetPath, "<target>"]]) {
  #|       if (val && val.length > 0) {
  #|         out = out.split(val).join(label);
  #|         const fwd = val.replace(/\\/g, "/");
  #|         if (fwd !== val) out = out.split(fwd).join(label);
  #|       }
  #|     }
  #|     out = out.replace(/[A-Za-z]:[\\/]+Users[\\/]+[^\\/'"\s]+/g, "<home>");
  #|     out = out.replace(/\/(?:Users|home)\/[^/'"\s]+/g, "<home>");
  #|     return out;
  #|   };
  #|   try {
  #|     if (fs.lstatSync(targetPath, {throwIfNoEntry:false})) {
  #|       return "target file already exists (refusing to overwrite)";
  #|     }
  #|     const dir = path.dirname(targetPath);
  #|     const base = path.basename(targetPath);
  #|     const nonce = process.pid + "-" + Date.now() + "-" + Math.floor(Math.random() * 1e9);
  #|     const candidate = path.join(dir, "." + base + ".exportdrift-stage-" + nonce);
  #|     const fd = fs.openSync(candidate, fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL, 0o600);
  #|     stagePath = candidate;
  #|     try {
  #|       const buf = Buffer.from(text, "utf8");
  #|       let written = 0;
  #|       while (written < buf.length) {
  #|         const n = fs.writeSync(fd, buf, written, buf.length - written);
  #|         if (!n) throw Error("write made no progress");
  #|         written += n;
  #|       }
  #|       fs.fsyncSync(fd);
  #|     } finally {
  #|       fs.closeSync(fd);
  #|     }
  #|     // A rename fallback can overwrite a concurrently created target.
  #|     fs.linkSync(stagePath, targetPath);
  #|     return "";
  #|   } catch (error) {
  #|     if (error && error.code === "EEXIST") {
  #|       return "target file already exists (refusing to overwrite)";
  #|     }
  #|     return sanitize(error && error.message ? error.message : String(error));
  #|   } finally {
  #|     if (stagePath) {
  #|       try { fs.unlinkSync(stagePath); } catch {}
  #|     }
  #|   }
  #| }

///|
extern "js" fn node_read_utf8_limited(
  path : String,
  max_bytes : Int32,
) -> IoResult =
  #| (filePath, maxBytes) => {
  #|   const sanitize = (msg) => {
  #|     let out = String(msg).replace(/[\u0000-\u001f]/g, ch => JSON.stringify(ch).slice(1, -1));
  #|     if (filePath && filePath.length > 0) {
  #|       out = out.split(filePath).join("<path>");
  #|       const fwd = filePath.replace(/\\/g, "/");
  #|       if (fwd !== filePath) out = out.split(fwd).join("<path>");
  #|     }
  #|     out = out.replace(/[A-Za-z]:[\\/]+Users[\\/]+[^\\/'"\s]+/g, "<home>");
  #|     out = out.replace(/\/(?:Users|home)\/[^/'"\s]+/g, "<home>");
  #|     return out;
  #|   };
  #|   try {
  #|     if (typeof process.getBuiltinModule !== "function") {
  #|       throw Error("ExportDrift requires Node.js 22.4 or newer");
  #|     }
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     const stat = fs.statSync(filePath);
  #|     if (!stat.isFile()) throw Error("expected a regular file");
  #|     if (stat.size > maxBytes) {
  #|       return { text: "", eof: false, error: "" };
  #|     }
  #|     const data = fs.readFileSync(filePath);
  #|     if (data.length > maxBytes) {
  #|       return { text: "", eof: false, error: "" };
  #|     }
  #|     const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(data);
  #|     return { text, eof: true, error: "" };
  #|   } catch (error) {
  #|     return { text: "", eof: false, error: sanitize(error && error.message ? error.message : String(error)) };
  #|   }
  #| }

///|
extern "js" fn node_install_cancel_hook(on_cancel : () -> Unit) -> () -> Unit =
  #| (onCancel) => {
  #|   const handler = () => { onCancel(); };
  #|   process.on("SIGINT", handler);
  #|   process.on("SIGTERM", handler);
  #|   return () => {
  #|     process.off("SIGINT", handler);
  #|     process.off("SIGTERM", handler);
  #|   };
  #| }

///|
#derive(FromJson)
priv struct DirScanResult {
  error : String
  files : Array[String]
  read_errors : Map[String, String]
  scan_errors : Array[@drift.ScanError]
}

///|
extern "js" fn node_verify_directory(root : String) -> String =
  #| (root) => {
  #|   const sanitize = (msg) => {
  #|     let out = String(msg).replace(/[\u0000-\u001f]/g, ch => JSON.stringify(ch).slice(1, -1));
  #|     if (root && root.length > 0) {
  #|       out = out.split(root).join("<root>");
  #|       const fwd = root.replace(/\\/g, "/");
  #|       if (fwd !== root) out = out.split(fwd).join("<root>");
  #|     }
  #|     out = out.replace(/[A-Za-z]:[\\/]+Users[\\/]+[^\\/'"\s]+/g, "<home>");
  #|     out = out.replace(/\/(?:Users|home)\/[^/'"\s]+/g, "<home>");
  #|     return out;
  #|   };
  #|   try {
  #|     if (typeof process.getBuiltinModule !== "function") {
  #|       throw Error("ExportDrift requires Node.js 22.4 or newer");
  #|     }
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     const stat = fs.statSync(root);
  #|     if (!stat.isDirectory()) return "expected a directory";
  #|     return "";
  #|   } catch (error) {
  #|     const code = error && error.code ? error.code : "";
  #|     const msg = sanitize(error && error.message ? error.message : String(error));
  #|     if (code === "EACCES" || code === "EPERM") {
  #|       return "EACCES:" + msg;
  #|     }
  #|     return msg;
  #|   }
  #| }

///|
fn verify_directory_root(root : String) -> @drift.ScanError? raise CliError {
  let err = node_verify_directory(root)
  if err.is_empty() {
    None
  } else if err.has_prefix("EACCES:") {
    Some({ path: ".", kind: "root_read_error", error: err[7:].to_owned(), })
  } else {
    raise CliError("Directory \{Json(root).stringify()}: \{err}")
  }
}

///|
fn scan_directory(root : String) -> DirScanResult raise CliError {
  scan_directory_subset(root, [])
}

///|
fn scan_directory_subset(
  root : String,
  sub_dirs : Array[String],
  csv_only~ : Bool = false,
) -> DirScanResult raise CliError {
  let raw = node_scan_directory(
    root,
    ToJson::to_json(sub_dirs).stringify(),
    csv_only,
  )
  let parsed : DirScanResult = @json.from_json(@json.parse(raw)) catch {
    error =>
      raise CliError(
        "Directory \{Json(root).stringify()}: \{error.to_string()}",
      )
  }
  if !parsed.error.is_empty() {
    raise CliError("Directory \{Json(root).stringify()}: \{parsed.error}")
  }
  parsed
}

///|
fn read_retry_plan(
  path : String,
  contract : @drift.PreparedContract,
  policy : @drift.CheckPolicy,
  strict_binding : Bool,
  fail_on_empty~ : Bool? = None,
) -> @drift.RetryPlan raise CliError {
  let label = Json(path).stringify()
  let max_mib = 16
  let res = unpack(node_read_utf8_limited(path, max_mib * 1024 * 1024)) catch {
    CliError(msg) => raise CliError("Batch report \{label}: \{msg}")
  }
  if !res.eof() {
    raise CliError("Batch report \{label}: report exceeds \{max_mib} MiB")
  }
  @drift.parse_retry_report(
    res.text(),
    contract,
    current_policy=Some(policy),
    current_fail_on_empty=fail_on_empty,
    strict_binding~,
  ) catch {
    @drift.InvalidRetryReport(msg) =>
      raise CliError("Batch report \{label}: \{diagnostic_detail(msg)}")
  }
}

///|
extern "js" fn node_stream_normalize(
  input_path : String,
  output_path : String,
  is_cancelled : () -> Bool,
  feed_chunk : (String, Bool, (String) -> String) -> String,
) -> String =
  #| (inputPath, outputPath, isCancelled, feedChunk) => {
  #|   let inFd = -1;
  #|   let outFd = -1;
  #|   let stagePath = "";
  #|   const sanitize = (msg) => {
  #|     let out = String(msg).replace(/[\u0000-\u001f]/g, ch => JSON.stringify(ch).slice(1, -1));
  #|     for (const [val, label] of [[stagePath, "<stage>"], [inputPath, "<input>"], [outputPath, "<output>"]]) {
  #|       if (val && val.length > 0) {
  #|         out = out.split(val).join(label);
  #|         const fwd = val.replace(/\\/g, "/");
  #|         if (fwd !== val) out = out.split(fwd).join(label);
  #|       }
  #|     }
  #|     out = out.replace(/[A-Za-z]:[\\/]+Users[\\/]+[^\\/'"\s]+/g, "<home>");
  #|     out = out.replace(/\/(?:Users|home)\/[^/'"\s]+/g, "<home>");
  #|     return out;
  #|   };
  #|   try {
  #|     if (typeof process.getBuiltinModule !== "function") {
  #|       throw Error("ExportDrift requires Node.js 22.4 or newer");
  #|     }
  #|     const fs = process.getBuiltinModule("node:fs");
  #|     const path = process.getBuiltinModule("node:path");
  #|     if (fs.lstatSync(outputPath, {throwIfNoEntry:false})) {
  #|       return "IO:Output " + JSON.stringify(outputPath) + ": target file already exists (refusing to overwrite)";
  #|     }
  #|     const inFlags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0);
  #|     inFd = fs.openSync(inputPath, inFlags);
  #|     const inStat = fs.fstatSync(inFd);
  #|     if (!inStat.isFile()) {
  #|       return "IO:CSV " + JSON.stringify(inputPath) + ": expected a regular file";
  #|     }
  #|     const resolvedIn = fs.realpathSync(inputPath);
  #|     const outDir = path.dirname(path.resolve(outputPath));
  #|     const resolvedOutDir = fs.realpathSync(outDir);
  #|     const resolvedOut = path.join(resolvedOutDir, path.basename(outputPath));
  #|     if (resolvedIn === resolvedOut) {
  #|       return "IO:Output " + JSON.stringify(outputPath) + ": output path must differ from input file";
  #|     }
  #|     const base = path.basename(outputPath);
  #|     const nonce = process.pid + "-" + Date.now() + "-" + Math.floor(Math.random() * 1e9);
  #|     const candidate = path.join(resolvedOutDir, "." + base + ".exportdrift-stage-" + nonce);
  #|     outFd = fs.openSync(candidate, fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL, 0o600);
  #|     stagePath = candidate;
  #|
  #|     const writeChunk = (text) => {
  #|       try {
  #|         const buf = Buffer.from(text, "utf8");
  #|         let written = 0;
  #|         while (written < buf.length) {
  #|           const n = fs.writeSync(outFd, buf, written, buf.length - written);
  #|           if (!n) throw Error("write made no progress");
  #|           written += n;
  #|         }
  #|         return "";
  #|       } catch (err) {
  #|         return sanitize(err.message);
  #|       }
  #|     };
  #|
  #|     const readBuf = Buffer.allocUnsafe(65536);
  #|     const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
  #|     while (true) {
  #|       if (isCancelled()) {
  #|         return "CANCELLED:normalization cancelled; output was not published";
  #|       }
  #|       const received = fs.readSync(inFd, readBuf, 0, readBuf.length, null);
  #|       if (received === 0) {
  #|         let tail = "";
  #|         try {
  #|           tail = decoder.decode(new Uint8Array(0), { stream: false });
  #|         } catch {
  #|           return "IO:CSV " + JSON.stringify(inputPath) + ": invalid UTF-8";
  #|         }
  #|         const err = feedChunk(tail, true, writeChunk);
  #|         if (err) return err;
  #|         break;
  #|       }
  #|       let chunkText = "";
  #|       try {
  #|         chunkText = decoder.decode(readBuf.subarray(0, received), { stream: true });
  #|       } catch {
  #|         return "IO:CSV " + JSON.stringify(inputPath) + ": invalid UTF-8";
  #|       }
  #|       const err = feedChunk(chunkText, false, writeChunk);
  #|       if (err) return err;
  #|     }
  #|
  #|     if (isCancelled()) {
  #|       return "CANCELLED:normalization cancelled; output was not published";
  #|     }
  #|     fs.fsyncSync(outFd);
  #|     fs.closeSync(outFd);
  #|     outFd = -1;
  #|
  #|     // A rename fallback can overwrite a concurrently created target.
  #|     fs.linkSync(stagePath, outputPath);
  #|     return "";
  #|   } catch (error) {
  #|     if (error && error.code === "EEXIST") {
  #|       return "IO:Output " + JSON.stringify(outputPath) + ": target file already exists (refusing to overwrite)";
  #|     }
  #|     return "IO:" + sanitize(error && error.message ? error.message : String(error));
  #|   } finally {
  #|     const fs = typeof process.getBuiltinModule === "function" ? process.getBuiltinModule("node:fs") : null;
  #|     if (fs) {
  #|       if (inFd >= 0) { try { fs.closeSync(inFd); } catch {} }
  #|       if (outFd >= 0) { try { fs.closeSync(outFd); } catch {} }
  #|       if (stagePath) { try { fs.unlinkSync(stagePath); } catch {} }
  #|     }
  #|   }
  #| }

///|
fn write_report_safely(path : String, text : String) -> Unit raise CliError {
  let err = node_write_new_file(path, text + "\n")
  if !err.is_empty() {
    raise CliError("Output \{Json(path).stringify()}: \{err}")
  }
}

///|
fn read_contract(path : String) -> @drift.PreparedContract raise {
  read_contract_with_options(path, @drift.ContractParseOptions::default())
}

///|
fn read_contract_with_options(
  path : String,
  options : @drift.ContractParseOptions,
) -> @drift.PreparedContract raise {
  let path_label = Json(path).stringify()
  try {
    // A 64 KiB CSV header can expand beyond 1 MiB in a pretty-printed snapshot.
    let max_mib = 4
    let prefix = unpack(
      node_read_prefix(path, max_mib * 1024 * 1024, true, _ => false),
    )
    if !prefix.eof() {
      raise CliError("contract exceeds \{max_mib} MiB")
    }
    @drift.PreparedContract::parse_with_options(prefix.text(), options)
  } catch {
    CliError(message) | @drift.InvalidContract(message) =>
      raise CliError("Contract \{path_label}: \{diagnostic_detail(message)}")
    @json.JsonDecodeError((context, reason)) => {
      let pointer = context.to_string()
      let field = if pointer.is_empty() { "root" } else { pointer }
      let detail = match reason.split_once("::from_json: ") {
        Some((_, message)) => message.to_owned()
        None => reason
      }
      raise CliError(
        "Contract \{path_label}: \{field}: \{diagnostic_detail(detail)}",
      )
    }
    error =>
      raise CliError(
        "Contract \{path_label}: \{diagnostic_detail(error.to_string())}",
      )
  }
}
