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
