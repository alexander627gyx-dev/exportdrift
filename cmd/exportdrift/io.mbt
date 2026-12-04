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
// Latin-1 provides a reversible byte-to-character mapping for scanning a prefix.
// UTF-8 validation is performed on the header itself, after finding its boundary.
extern "js" fn node_read_prefix(path : String, limit : Int32) -> String =
  #| (path, limit) => {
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
  #|       return JSON.stringify({ text: data.toString("latin1", 0, size), eof: size <= limit, error: "" });
  #|     } finally {
  #|       fs.closeSync(fd);
  #|     }
  #|   } catch (error) {
  #|     return JSON.stringify({ text: "", eof: false, error: String(error.message) });
  #|   }
  #| }

///|
extern "js" fn node_decode_utf8(text : String, preserve_bom : Bool) -> String =
  #| (text, preserve_bom) => {
  #|   try {
  #|     return JSON.stringify({
  #|       text: new TextDecoder("utf-8", { fatal: true, ignoreBOM: preserve_bom }).decode(Buffer.from(text, "latin1")),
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
fn read_header(
  path : String,
  delimiter : @drift.Delimiter,
) -> Array[String] raise {
  let max_bytes = 65536
  let prefix = unpack(node_read_prefix(path, max_bytes))
  let bom = "\u{00ef}\u{00bb}\u{00bf}"
  let skipped = if prefix.text.has_prefix(bom) { 3 } else { 0 }
  let raw = prefix.text[skipped:].to_owned()
  let length = @drift.header_length(raw, delimiter, eof=prefix.eof) catch {
    @drift.IncompleteHeader => raise CliError("CSV header exceeds 65536 bytes")
    error => raise CliError(error.description())
  }
  if length + skipped > max_bytes {
    raise CliError("CSV header exceeds 65536 bytes")
  }
  let bytes = prefix.text[:length + skipped].to_owned()
  let header = unpack(node_decode_utf8(bytes, true)).text
  @drift.parse_header(header, delimiter) catch {
    error => raise CliError(error.description())
  }
}

///|
fn read_contract(path : String) -> @drift.Contract raise {
  let prefix = unpack(node_read_prefix(path, 1048576))
  if !prefix.eof {
    raise CliError("contract exceeds 1 MiB")
  }
  @drift.parse_contract(unpack(node_decode_utf8(prefix.text, false)).text)
}
