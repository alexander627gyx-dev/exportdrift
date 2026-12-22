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
fn unpack(result : IoResult) -> IoResult raise CliError {
  let error = result.error()
  if !error.is_empty() {
    raise CliError(error)
  }
  result
}

///|

///|
extern "js" fn node_join_path(root : String, rel : String) -> String =
  #| (root, rel) => {
  #|   const path = process.getBuiltinModule("node:path");
  #|   if (path.isAbsolute(rel)) return rel;
  #|   return path.join(root, ...rel.split("/"));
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
