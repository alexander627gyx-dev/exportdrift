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
