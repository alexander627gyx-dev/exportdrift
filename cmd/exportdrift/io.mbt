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
  #|     // Node includes the raw filename in filesystem diagnostics.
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
) -> Array[String] raise CliError {
  try {
    let max_bytes = 65536
    let scanner = @drift.HeaderScanner::new(delimiter)
    let mut completed : Int32? = None
    let mut scanned = 0
    let prefix = unpack(
      node_read_prefix(path, max_bytes, false, bytes => {
        let skipped = if scanned == 0 { csv_bom_length(bytes) } else { 0 }
        let raw = bytes[skipped:].to_owned()
        try {
          completed = scanner.feed(raw)
          scanned += bytes.length()
          completed is Some(_)
        } catch {
          // Replay just this failing chunk below, where the complete byte
          // prefix is available to compute the diagnostic's scalar position.
          _ => true
        }
      }),
    )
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
          raise CliError(header_error_message(error, raw, eof~))
        }
      }
      match result {
        Some(n) => n
        None => raise CliError("CSV header exceeds 65536 bytes")
      }
    }
    if length + skipped > max_bytes {
      raise CliError("CSV header exceeds 65536 bytes")
    }
    let bytes = text[:length + skipped].to_owned()
    let header = unpack(node_decode_header(bytes, false)).text()
    @drift.parse_header(header, delimiter) catch {
      error => raise CliError(error.description())
    }
  } catch {
    CliError(message) =>
      raise CliError("CSV \{Json(path).stringify()}: \{message}")
  }
}

///|
fn read_contract(path : String) -> @drift.PreparedContract raise {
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
    @drift.PreparedContract::parse(prefix.text())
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
