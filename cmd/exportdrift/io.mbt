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
extern "js" fn stderr(text : String) -> Unit =
  #| (text) => { process.stderr.write(text + "\n"); }

///|
extern "js" fn exit_with(code : Int32) -> Unit =
  #| (code) => { process.exitCode = code; }

///|
// CSV scans a growing Latin-1 prefix with the library's CSV grammar.
// Contracts decode only after reaching EOF within the byte limit.
extern "js" fn node_read_prefix(
  path : String,
  limit : Int32,
  utf8 : Bool,
  header_finished : (String) -> Bool,
) -> IoResult =
  #| (path, limit, utf8, headerFinished) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   try {
  #|     const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0);
  #|     const fd = fs.openSync(path, flags);
  #|     try {
  #|       if (!fs.fstatSync(fd).isFile()) throw Error("expected a regular file");
  #|       const data = Buffer.alloc(limit + 1);
  #|       const lf = 0x0a;
  #|       const cr = 0x0d;
  #|       let size = 0;
  #|       let eof = false;
  #|       let checked = 0;
  #|       let nextEnd = utf8 ? data.length : Math.min(4096, data.length);
  #|       while (size < data.length) {
  #|         const received = fs.readSync(fd, data, size, nextEnd - size, null);
  #|         if (received === 0) {
  #|           eof = true;
  #|           break;
  #|         }
  #|         size += received;
  #|         if (!utf8 && size === nextEnd && size < data.length) {
  #|           const chunk = data.subarray(checked, size);
  #|           if (chunk.includes(lf) || chunk.includes(cr)) {
  #|             const text = data.toString("latin1", 0, size);
  #|             if (headerFinished(text)) return { text, eof: false, error: "" };
  #|           }
  #|           checked = size;
  #|           nextEnd = Math.min(nextEnd * 2, data.length);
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
extern "js" fn node_decode_header(text : String) -> IoResult =
  #| (text) => {
  #|   try {
  #|     return {
  #|       text: new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(Buffer.from(text, "latin1")),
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
  if end > bytes.length() && !eof {
    // The read boundary may fall inside this character.
    let before = unpack(node_decode_header(bytes[:position - 1].to_owned()))
    return before.text().char_length() + 1
  }
  let decoded = unpack(node_decode_header(bytes.clamped_view(end~).to_owned()))
  decoded.text().char_length()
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
      ignore(unpack(node_decode_header(bytes)))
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
    let prefix = unpack(
      node_read_prefix(path, max_bytes, false, bytes => {
        let skipped = csv_bom_length(bytes)
        let raw = bytes[skipped:].to_owned()
        try {
          ignore(@drift.header_length(raw, delimiter, eof=false))
          true
        } catch {
          @drift.IncompleteHeader => false
          @drift.TextAfterQuote(position) =>
            utf8_scalar_end(raw, position) <= raw.length()
          _ => true
        }
      }),
    )
    let text = prefix.text()
    let skipped = csv_bom_length(text)
    let raw = text[skipped:].to_owned()
    let eof = prefix.eof()
    let length = @drift.header_length(raw, delimiter, eof~) catch {
      @drift.IncompleteHeader =>
        raise CliError("CSV header exceeds 65536 bytes")
      error => raise CliError(header_error_message(error, raw, eof~))
    }
    if length + skipped > max_bytes {
      raise CliError("CSV header exceeds 65536 bytes")
    }
    let bytes = text[:length + skipped].to_owned()
    let header = unpack(node_decode_header(bytes)).text()
    @drift.parse_header(header, delimiter) catch {
      error => raise CliError(error.description())
    }
  } catch {
    CliError(message) =>
      raise CliError("CSV \{Json(path).stringify()}: \{message}")
  }
}

///|
fn read_contract(path : String) -> @drift.Contract raise {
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
    @drift.parse_contract(prefix.text())
  } catch {
    CliError(message) | @drift.InvalidContract(message) =>
      raise CliError("Contract \{path_label}: \{message}")
    error => raise CliError("Contract \{path_label}: \{error.to_string()}")
  }
}
