///|
#derive(FromJson)
priv struct IoResult {
  text : String
  eof : Bool
  error : String
}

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
// CSV uses Latin-1 to locate the header without decoding bytes in later rows.
// Contracts can be decoded directly from the bounded buffer.
extern "js" fn node_read_prefix(
  path : String,
  limit : Int32,
  utf8 : Bool,
) -> String =
  #| (path, limit, utf8) => {
  #|   const fs = process.getBuiltinModule("node:fs");
  #|   try {
  #|     const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0);
  #|     const fd = fs.openSync(path, flags);
  #|     try {
  #|       if (!fs.fstatSync(fd).isFile()) throw Error("expected a regular file");
  #|       const data = Buffer.alloc(limit + 1);
  #|       let size = 0;
  #|       while (size < data.length) {
  #|         const received = fs.readSync(fd, data, size, data.length - size, null);
  #|         if (received === 0) break;
  #|         size += received;
  #|       }
  #|       const eof = size <= limit;
  #|       let text = "";
  #|       if (!utf8) {
  #|         text = data.toString("latin1", 0, size);
  #|       } else if (eof) {
  #|         try {
  #|           text = new TextDecoder("utf-8", { fatal: true }).decode(data.subarray(0, size));
  #|         } catch {
  #|           return JSON.stringify({ text: "", eof, error: "invalid UTF-8" });
  #|         }
  #|       }
  #|       return JSON.stringify({ text, eof, error: "" });
  #|     } finally {
  #|       fs.closeSync(fd);
  #|     }
  #|   } catch (error) {
  #|     return JSON.stringify({ text: "", eof: false, error: String(error.message) });
  #|   }
  #| }

///|
extern "js" fn node_decode_header(text : String) -> String =
  #| (text) => {
  #|   try {
  #|     return JSON.stringify({
  #|       text: new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(Buffer.from(text, "latin1")),
  #|       eof: true, error: ""
  #|     });
  #|   } catch {
  #|     return JSON.stringify({ text: "", eof: true, error: "invalid UTF-8" });
  #|   }
  #| }

///|
fn unpack(data : String) -> IoResult raise {
  let result : IoResult = @json.from_json(@json.parse(data))
  if !result.error.is_empty() {
    raise CliError(result.error)
  }
  result
}

///|
fn header_character_position(bytes : String, position : Int32) -> Int32 raise {
  // Decode the bytes before the offending character to count Unicode scalars.
  let before = unpack(node_decode_header(bytes[:position - 1].to_owned()))
  before.text.char_length() + 1
}

///|
fn header_error_message(
  error : @drift.HeaderError,
  bytes : String,
) -> String raise {
  match error {
    @drift.UnexpectedQuote(position) =>
      "unexpected quote at position \{header_character_position(bytes, position)}"
    @drift.TextAfterQuote(position) =>
      "unexpected text after a closing quote at position \{header_character_position(bytes, position)}"
    @drift.NulInHeader(position) =>
      "NUL in the CSV header at position \{header_character_position(bytes, position)}"
    _ => error.description()
  }
}

///|
fn read_header(
  path : String,
  delimiter : @drift.Delimiter,
) -> Array[String] raise {
  try {
    let max_bytes = 65536
    let prefix = unpack(node_read_prefix(path, max_bytes, false))
    let bom = "\u{00ef}\u{00bb}\u{00bf}"
    let skipped = if prefix.text.has_prefix(bom) { 3 } else { 0 }
    let raw = prefix.text[skipped:].to_owned()
    let length = @drift.header_length(raw, delimiter, eof=prefix.eof) catch {
      @drift.IncompleteHeader =>
        raise CliError("CSV header exceeds 65536 bytes")
      error => raise CliError(header_error_message(error, raw))
    }
    if length + skipped > max_bytes {
      raise CliError("CSV header exceeds 65536 bytes")
    }
    let bytes = prefix.text[:length + skipped].to_owned()
    let header = unpack(node_decode_header(bytes)).text
    @drift.parse_header(header, delimiter) catch {
      error => raise CliError(error.description())
    }
  } catch {
    CliError(message) =>
      raise CliError("CSV \{Json(path).stringify()}: \{message}")
    error =>
      raise CliError("CSV \{Json(path).stringify()}: \{error.to_string()}")
  }
}

///|
fn read_contract(path : String) -> @drift.Contract raise {
  let path_label = Json(path).stringify()
  try {
    // A 64 KiB CSV header can expand beyond 1 MiB in a pretty-printed snapshot.
    let max_mib = 4
    let prefix = unpack(node_read_prefix(path, max_mib * 1024 * 1024, true))
    if !prefix.eof {
      raise CliError("contract exceeds \{max_mib} MiB")
    }
    @drift.parse_contract(prefix.text)
  } catch {
    CliError(message) | @drift.InvalidContract(message) =>
      raise CliError("Contract \{path_label}: \{message}")
    error => raise CliError("Contract \{path_label}: \{error.to_string()}")
  }
}
