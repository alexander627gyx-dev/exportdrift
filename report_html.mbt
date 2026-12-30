///|
/// Maximum column nodes drawn per side in a single SVG mapping diagram so
/// ultra-wide headers (e.g. 16,000 columns) stay responsive in browsers.
let html_max_svg_nodes : Int32 = 48

///|
/// Maximum file rows rendered in an HTML batch table; all failing rows are
/// prioritized before compatible rows when a batch exceeds this threshold.
let html_max_batch_rows : Int32 = 500

///|
/// Format a four-digit uppercase hexadecimal Unicode escape like `\u202E`.
fn html_hex_escape(code : Int32) -> String {
  let digits = "0123456789ABCDEF"
  let buf = StringBuilder()
  buf.write_string("\\u")
  for shift in [12, 8, 4, 0] {
    let nibble = (code >> shift) & 0xF
    buf.write_char(digits.get_char(nibble).unwrap_or('0'))
  }
  buf.to_string()
}

///|
/// Escape text for safe insertion into HTML text nodes, attributes, and SVG labels.
/// Also neutralizes C0/C1/Bidi control characters into visible Unicode escapes.
fn escape_html(text : String) -> String {
  let buf = StringBuilder()
  for ch in text {
    let code = ch.to_int()
    match ch {
      '&' => buf.write_string("&amp;")
      '<' => buf.write_string("&lt;")
      '>' => buf.write_string("&gt;")
      '"' => buf.write_string("&quot;")
      '\'' => buf.write_string("&#39;")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ =>
        if code < 0x20 ||
          (code >= 0x7F && code <= 0x9F) ||
          code == 0x2028 ||
          code == 0x2029 ||
          (code >= 0x202A && code <= 0x202E) ||
          (code >= 0x2066 && code <= 0x2069) ||
          code == 0x200E ||
          code == 0x200F {
          buf.write_string(html_hex_escape(code))
        } else {
          buf.write_char(ch)
        }
    }
  }
  buf.to_string()
}

///|
/// Truncate overly long labels for compact SVG boxes while preserving full text in tables.
fn svg_label(text : String, max_chars : Int32) -> String {
  let chars = text.to_array()
  if chars.length() <= max_chars {
    return escape_html(text)
  }
  let buf = StringBuilder()
  for i = 0; i < max_chars - 1; i = i + 1 {
    buf.write_char(chars[i])
  }
  buf.write_char('…')
  escape_html(buf.to_string())
}

///|
fn format_one_decimal(value : Double) -> String {
  let scaled = (value * 10.0 + 0.5).to_int()
  let whole = scaled / 10
  let frac = scaled % 10
  "\{whole}.\{frac}"
}

///|
fn html_styles() -> String {
  let css =
    #|:root{--bg:#f8fafc;--card:#ffffff;--subtle:#f1f5f9;--border:#e2e8f0;--text:#0f172a;--muted:#475569;--ok:#059669;--ok-bg:#ecfdf5;--warn:#d97706;--warn-bg:#fffbeb;--bad:#e11d48;--bad-bg:#fff1f2;--accent:#4f46e5;--accent-bg:#eef2ff;--mono:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;--sans:system-ui,-apple-system,"Segoe UI",Roboto,"Noto Sans SC",sans-serif}
    #|html[data-theme="dark"]{--bg:#0b1120;--card:#111827;--subtle:#1e293b;--border:#334155;--text:#f1f5f9;--muted:#94a3b8;--ok:#34d399;--ok-bg:#064e3b;--warn:#fbbf24;--warn-bg:#451a03;--bad:#fb7185;--bad-bg:#4c0519;--accent:#818cf8;--accent-bg:#1e1b4b}
    #|*{box-sizing:border-box}
    #|body{margin:0;background:var(--bg);color:var(--text);font-family:var(--sans);line-height:1.55;-webkit-font-smoothing:antialiased}
    #|.wrap{max-width:1160px;margin:0 auto;padding:24px 20px 56px}
    #|.topbar{display:flex;flex-wrap:wrap;gap:14px;align-items:center;justify-content:space-between;background:var(--card);border:1px solid var(--border);border-radius:16px;padding:20px 24px;box-shadow:0 4px 20px rgba(15,23,42,.05)}
    #|.brand{display:flex;align-items:center;gap:12px}
    #|.logo{width:38px;height:38px;border-radius:10px;background:linear-gradient(135deg,#4f46e5,#06b6d4);color:#fff;display:grid;place-items:center;font-weight:800;font-size:16px;letter-spacing:-.5px}
    #|h1{margin:0;font-size:20px;line-height:1.25}
    #|.sub{margin:2px 0 0;color:var(--muted);font-size:13px}
    #|.top-actions{display:flex;align-items:center;gap:10px}
    #|.badge{display:inline-flex;align-items:center;gap:6px;padding:4px 11px;border-radius:999px;font-size:12px;font-weight:700;letter-spacing:.02em;white-space:nowrap}
    #|.badge-ok{background:var(--ok-bg);color:var(--ok);border:1px solid color-mix(in srgb,var(--ok) 30%,transparent)}
    #|.badge-warn{background:var(--warn-bg);color:var(--warn);border:1px solid color-mix(in srgb,var(--warn) 35%,transparent)}
    #|.badge-bad{background:var(--bad-bg);color:var(--bad);border:1px solid color-mix(in srgb,var(--bad) 30%,transparent)}
    #|.badge-accent{background:var(--accent-bg);color:var(--accent);border:1px solid color-mix(in srgb,var(--accent) 30%,transparent)}
    #|.badge-muted{background:var(--subtle);color:var(--muted);border:1px solid var(--border)}
    #|.btn{cursor:pointer;border:1px solid var(--border);background:var(--card);color:var(--text);padding:6px 12px;border-radius:9px;font-size:12px;font-weight:600;transition:all .15s}
    #|.btn:hover{border-color:var(--accent);color:var(--accent)}
    #|.btn.active{background:var(--accent);border-color:var(--accent);color:#fff}
    #|.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:12px;margin-top:18px}
    #|.kpi{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:14px 16px}
    #|.kpi-label{font-size:12px;color:var(--muted);font-weight:600}
    #|.kpi-val{font-size:24px;font-weight:800;margin-top:4px;font-variant-numeric:tabular-nums}
    #|.kpi-ok .kpi-val{color:var(--ok)}.kpi-warn .kpi-val{color:var(--warn)}.kpi-bad .kpi-val{color:var(--bad)}.kpi-accent .kpi-val{color:var(--accent)}
    #|.card{background:var(--card);border:1px solid var(--border);border-radius:14px;padding:18px 20px;margin-top:18px}
    #|.card h2{margin:0 0 12px;font-size:15px;display:flex;align-items:center;justify-content:space-between;gap:10px}
    #|.meta-bar{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px}
    #|.chip{font-family:var(--mono);font-size:12px;background:var(--subtle);border:1px solid var(--border);padding:3px 9px;border-radius:7px;color:var(--text)}
    #|.svg-wrap{overflow-x:auto;border:1px solid var(--border);border-radius:12px;background:var(--subtle);padding:12px}
    #|.legend{display:flex;flex-wrap:wrap;gap:14px;margin-top:10px;font-size:12px;color:var(--muted)}
    #|.legend span{display:inline-flex;align-items:center;gap:6px}
    #|.dot{width:10px;height:10px;border-radius:50%;display:inline-block}
    #|table{width:100%;border-collapse:collapse;font-size:13px}
    #|th,td{text-align:left;padding:9px 10px;border-bottom:1px solid var(--border);vertical-align:top}
    #|th{font-size:12px;color:var(--muted);font-weight:700;background:var(--subtle)}
    #|tr:last-child td{border-bottom:none}
    #|code{font-family:var(--mono);font-size:12px;background:var(--subtle);padding:2px 6px;border-radius:5px}
    #|.toolbar{display:flex;flex-wrap:wrap;gap:8px;align-items:center;justify-content:space-between;margin-bottom:12px}
    #|.filter-group{display:flex;flex-wrap:wrap;gap:6px}
    #|.search{border:1px solid var(--border);background:var(--bg);color:var(--text);border-radius:8px;padding:6px 10px;font-size:13px;min-width:220px}
    #|.grid-2{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:16px;align-items:start}
    #|.diff-item{border:1px solid var(--border);border-left:4px solid var(--border);border-radius:10px;padding:12px 14px;margin-bottom:10px;background:var(--bg)}
    #|.diff-item[data-sev="breaking"]{border-left-color:var(--bad)}
    #|.diff-item[data-sev="manual_review"]{border-left-color:var(--warn)}
    #|.diff-item[data-sev="compatible"]{border-left-color:var(--ok)}
    #|.diff-head{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-bottom:6px}
    #|.diff-mig{margin-top:6px;font-size:12px;color:var(--muted)}
    #|.tabs{display:flex;flex-wrap:wrap;gap:8px;margin-top:18px;border-bottom:1px solid var(--border);padding-bottom:10px}
    #|.tab-panel[hidden]{display:none}
    #|.note{font-size:12px;color:var(--muted);background:var(--subtle);border:1px dashed var(--border);border-radius:10px;padding:10px 12px;margin-top:10px}
    #|details summary{cursor:pointer;font-weight:600;color:var(--accent);font-size:12px}
    #|.footer{margin-top:26px;text-align:center;font-size:12px;color:var(--muted)}
  css
}

///|
fn html_script() -> String {
  let js =
    #|(() => {
    #|  const root = document.documentElement;
    #|  const btn = document.getElementById("theme-toggle");
    #|  if (window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches) {
    #|    root.setAttribute("data-theme", "dark");
    #|  }
    #|  if (btn) {
    #|    btn.addEventListener("click", () => {
    #|      const dark = root.getAttribute("data-theme") === "dark";
    #|      root.setAttribute("data-theme", dark ? "light" : "dark");
    #|    });
    #|  }
    #|  document.querySelectorAll("[data-tabs]").forEach(group => {
    #|    const btns = group.querySelectorAll("[data-tab-target]");
    #|    btns.forEach(b => b.addEventListener("click", () => {
    #|      const id = b.getAttribute("data-tab-target");
    #|      btns.forEach(x => x.classList.toggle("active", x === b));
    #|      const scope = group.getAttribute("data-tabs");
    #|      document.querySelectorAll('[data-tab-group="' + scope + '"]').forEach(p => {
    #|        p.hidden = p.id !== id;
    #|      });
    #|    }));
    #|  });
    #|  document.querySelectorAll("[data-filter-box]").forEach(box => {
    #|    let active = "all";
    #|    const search = box.querySelector("[data-filter-search]");
    #|    const rows = box.querySelectorAll("[data-filter-row]");
    #|    const apply = () => {
    #|      const q = search ? search.value.trim().toLowerCase() : "";
    #|      rows.forEach(r => {
    #|        const st = r.getAttribute("data-status") || "";
    #|        const hay = (r.getAttribute("data-haystack") || "").toLowerCase();
    #|        const okStatus = active === "all" || (active === "issues" ? st !== "compatible" : st === active);
    #|        const okQuery = !q || hay.includes(q);
    #|        r.hidden = !(okStatus && okQuery);
    #|      });
    #|    };
    #|    box.querySelectorAll("[data-filter-btn]").forEach(b => b.addEventListener("click", () => {
    #|      active = b.getAttribute("data-filter-btn") || "all";
    #|      box.querySelectorAll("[data-filter-btn]").forEach(x => x.classList.toggle("active", x === b));
    #|      apply();
    #|    }));
    #|    if (search) search.addEventListener("input", apply);
    #|  });
    #|})();
  js
}

///|
fn html_document(
  title : String,
  subtitle : String,
  badge_cls : String,
  badge_text : String,
  body : String,
) -> String {
  let buf = StringBuilder()
  buf.write_string("<!doctype html>\n<html lang=\"zh-CN\">\n<head>\n")
  buf.write_string("<meta charset=\"utf-8\">\n")
  buf.write_string(
    "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n",
  )
  buf.write_string("<title>\{escape_html(title)}</title>\n")
  buf.write_string("<style>\n")
  buf.write_string(html_styles())
  buf.write_string("\n</style>\n</head>\n<body>\n<div class=\"wrap\">\n")
  buf.write_string("<header class=\"topbar\"><div class=\"brand\">")
  buf.write_string("<div class=\"logo\">ED</div><div>")
  buf.write_string("<h1>\{escape_html(title)}</h1>")
  buf.write_string("<p class=\"sub\">\{escape_html(subtitle)}</p>")
  buf.write_string("</div></div><div class=\"top-actions\">")
  buf.write_string(
    "<span class=\"badge \{badge_cls}\">\{escape_html(badge_text)}</span>",
  )
  buf.write_string(
    "<button id=\"theme-toggle\" class=\"btn\" type=\"button\">切换主题</button>",
  )
  buf.write_string("</div></header>\n")
  buf.write_string(body)
  buf.write_string(
    "\n<footer class=\"footer\">Generated offline by ExportDrift (pure MoonBit) · Zero external network assets</footer>\n",
  )
  buf.write_string("</div>\n<script>\n")
  buf.write_string(html_script())
  buf.write_string("\n</script>\n</body>\n</html>\n")
  buf.to_string()
}

///|
fn issue_human_summary(issue : Issue) -> String {
  let cols = issue.indices.map(fn(i) { (i + 1).to_string() }).join(", ")
  match issue.code {
    "empty_header" => "CSV 表头为空，不包含任何列"
    "blank_header" =>
      "输入第 \{cols} 列的列名为空或仅含空白字符"
    "nul_header" => "输入第 \{cols} 列的列名包含非法 NUL 字符"
    "duplicate_header" =>
      "列名 \"\{issue.name}\" 在输入第 \{cols} 列重复出现"
    "extra_column" =>
      if issue.blocking {
        "存在契约未声明的额外列 \"\{issue.name}\"（第 \{cols} 列），当前禁止额外列"
      } else {
        "包含允许的额外列 \"\{issue.name}\"（第 \{cols} 列）"
      }
    "missing_required" => "缺少必填规范列 \"\{issue.name}\""
    "alias_used" =>
      "输入第 \{cols} 列通过已登记别名映射到规范列 \"\{issue.name}\""
    "ambiguous_column" =>
      "输入第 \{cols} 列同时争用规范列 \"\{issue.name}\"，存在歧义风险"
    "order_changed" =>
      "输入第 \{cols} 列破坏了规范列的相对声明顺序"
    "zero_matched_columns" => "输入表头与契约声明列匹配数量为 0"
    "min_matched_columns" =>
      "实际匹配列数（\{issue.name}）低于最低数量阈值"
    "min_match_ratio" =>
      "实际匹配比例（\{issue.name}）低于最低比例阈值"
    "suspected_delimiter_mismatch" =>
      "输入第 \{cols} 列疑似使用了 \{issue.name} 分隔符而非契约声明分隔符"
    "invisible_char_header" =>
      "未匹配列名 \"\{issue.name}\"（第 \{cols} 列）包含零宽或控制字符"
    "edge_whitespace_header" =>
      "未匹配列名 \"\{issue.name}\"（第 \{cols} 列）包含首尾异常空白"
    _ => "字段 \"\{issue.name}\"（第 \{cols} 列）"
  }
}

///|
/// Render a vector SVG bipartite column mapping diagram connecting input CSV
/// columns (left) to canonical contract columns (right), highlighting exact
/// matches, aliases, order crossings, extras, missing required columns, and
/// multi-column ambiguity conflicts.
fn render_mapping_svg(
  report : Report,
  header : Array[String]?,
  contract : Contract?,
) -> String {
  // Build left nodes: (input_index, raw_name, kind_tag)
  let left_nodes : Array[(Int32, String, String)] = []
  let binding_by_input : Map[Int32, Binding] = Map([])
  for b in report.mapping {
    binding_by_input[b.index] = b
  }
  let ambiguous_inputs : Map[Int32, Bool] = Map([])
  let ambiguous_canon : Map[String, Array[Int32]] = Map([])
  let missing_canon : Map[String, Bool] = Map([])
  let order_inputs : Map[Int32, Bool] = Map([])
  let bad_inputs : Map[Int32, Bool] = Map([])
  for issue in report.issues {
    match issue.code {
      "ambiguous_column" => {
        ambiguous_canon[issue.name] = issue.indices
        for idx in issue.indices {
          ambiguous_inputs[idx] = true
        }
      }
      "missing_required" => missing_canon[issue.name] = true
      "order_changed" =>
        for idx in issue.indices {
          order_inputs[idx] = true
        }
      "blank_header"
      | "nul_header"
      | "duplicate_header"
      | "extra_column"
      | "invisible_char_header"
      | "edge_whitespace_header"
      | "suspected_delimiter_mismatch" =>
        if issue.blocking {
          for idx in issue.indices {
            bad_inputs[idx] = true
          }
        }
      _ => ()
    }
  }

  let mut left_truncated = 0
  match header {
    Some(cols) => {
      let limit = if cols.length() > html_max_svg_nodes {
        left_truncated = cols.length() - html_max_svg_nodes
        html_max_svg_nodes
      } else {
        cols.length()
      }
      for i = 0; i < limit; i = i + 1 {
        let kind = if ambiguous_inputs.contains(i) {
          "ambiguous"
        } else if bad_inputs.contains(i) {
          "error"
        } else if binding_by_input.get(i) is Some(b) {
          if b.observed == b.name {
            "exact"
          } else {
            "alias"
          }
        } else {
          "extra"
        }
        left_nodes.push((i, cols[i], kind))
      }
    }
    None => {
      // Reconstruct observed input nodes from bindings & issue indices.
      let seen_idx : Map[Int32, String] = Map([])
      for b in report.mapping {
        seen_idx[b.index] = b.observed
      }
      for issue in report.issues {
        for idx in issue.indices {
          if !seen_idx.contains(idx) {
            seen_idx[idx] = if issue.name.is_empty() {
              "col#\{idx + 1}"
            } else {
              issue.name
            }
          }
        }
      }
      let indices : Array[Int32] = []
      for idx, _ in seen_idx {
        indices.push(idx)
      }
      indices.sort()
      let limit = if indices.length() > html_max_svg_nodes {
        left_truncated = indices.length() - html_max_svg_nodes
        html_max_svg_nodes
      } else {
        indices.length()
      }
      for pos = 0; pos < limit; pos = pos + 1 {
        let idx = indices[pos]
        let raw = seen_idx.get_or_default(idx, "")
        let kind = if ambiguous_inputs.contains(idx) {
          "ambiguous"
        } else if bad_inputs.contains(idx) {
          "error"
        } else if binding_by_input.get(idx) is Some(b) {
          if b.observed == b.name {
            "exact"
          } else {
            "alias"
          }
        } else {
          "extra"
        }
        left_nodes.push((idx, raw, kind))
      }
    }
  }

  // Build right nodes: (canonical_name, required_flag, status_tag)
  let right_nodes : Array[(String, Bool, String)] = []
  let matched_canon : Map[String, Bool] = Map([])
  for b in report.mapping {
    matched_canon[b.name] = true
  }
  let mut right_truncated = 0
  match contract {
    Some(c) => {
      let limit = if c.columns.length() > html_max_svg_nodes {
        right_truncated = c.columns.length() - html_max_svg_nodes
        html_max_svg_nodes
      } else {
        c.columns.length()
      }
      for i = 0; i < limit; i = i + 1 {
        let col = c.columns[i]
        let status = if ambiguous_canon.contains(col.name) {
          "ambiguous"
        } else if missing_canon.contains(col.name) {
          "missing"
        } else if matched_canon.contains(col.name) {
          "matched"
        } else {
          "absent_opt"
        }
        right_nodes.push((col.name, col.required, status))
      }
    }
    None => {
      let added : Map[String, Bool] = Map([])
      for b in report.mapping {
        if !added.contains(b.name) {
          added[b.name] = true
          right_nodes.push((b.name, true, "matched"))
        }
      }
      for issue in report.issues {
        if (
            issue.code == "missing_required" || issue.code == "ambiguous_column"
          ) &&
          !issue.name.is_empty() &&
          !added.contains(issue.name) {
          added[issue.name] = true
          let st = if issue.code == "missing_required" {
            "missing"
          } else {
            "ambiguous"
          }
          right_nodes.push((issue.name, true, st))
        }
      }
      if right_nodes.length() > html_max_svg_nodes {
        right_truncated = right_nodes.length() - html_max_svg_nodes
        while right_nodes.length() > html_max_svg_nodes {
          ignore(right_nodes.pop())
        }
      }
    }
  }

  let rows_count = if left_nodes.length() > right_nodes.length() {
    left_nodes.length()
  } else {
    right_nodes.length()
  }
  if rows_count == 0 {
    return "<div class=\"note\">当前表头为空，无可供连线的列节点。</div>"
  }

  let row_h = 46
  let pad_top = 42
  let svg_w = 880
  let svg_h = pad_top + rows_count * row_h + 18
  let left_x = 18
  let box_w = 276
  let right_x = 586

  let left_y : Map[Int32, Int32] = Map([])
  for pos, node in left_nodes {
    left_y[node.0] = pad_top + pos * row_h + 17
  }
  let right_y : Map[String, Int32] = Map([])
  for pos, node in right_nodes {
    right_y[node.0] = pad_top + pos * row_h + 17
  }

  let buf = StringBuilder()
  buf.write_string("<div class=\"svg-wrap\">")
  buf.write_string(
    "<svg viewBox=\"0 0 \{svg_w} \{svg_h}\" width=\"100%\" style=\"min-width:640px;max-height:560px;display:block\" role=\"img\" aria-label=\"CSV Column Mapping Diagram\">",
  )
  buf.write_string(
    "<text x=\"\{left_x}\" y=\"24\" font-size=\"12\" font-weight=\"700\" fill=\"currentColor\" opacity=\"0.65\">INPUT CSV HEADER (1-BASED)</text>",
  )
  buf.write_string(
    "<text x=\"\{right_x}\" y=\"24\" font-size=\"12\" font-weight=\"700\" fill=\"currentColor\" opacity=\"0.65\">CANONICAL CONTRACT SCHEMA</text>",
  )

  // 1. Draw mapping curves for unique bindings.
  for b in report.mapping {
    if left_y.get(b.index) is Some(y1) && right_y.get(b.name) is Some(y2) {
      let x1 = left_x + box_w
      let x2 = right_x
      let cx1 = x1 + 115
      let cx2 = x2 - 115
      let is_alias = b.observed != b.name
      let is_reordered = order_inputs.contains(b.index)
      let stroke = if is_reordered {
        "#d97706"
      } else if is_alias {
        "#4f46e5"
      } else {
        "#059669"
      }
      let dash = if is_reordered { " stroke-dasharray=\"6 4\"" } else { "" }
      buf.write_string(
        "<path d=\"M \{x1} \{y1} C \{cx1} \{y1}, \{cx2} \{y2}, \{x2} \{y2}\" fill=\"none\" stroke=\"\{stroke}\" stroke-width=\"2.4\"\{dash} opacity=\"0.88\"/>",
      )
      buf.write_string(
        "<circle cx=\"\{x1}\" cy=\"\{y1}\" r=\"4\" fill=\"\{stroke}\"/>",
      )
      buf.write_string(
        "<circle cx=\"\{x2}\" cy=\"\{y2}\" r=\"4\" fill=\"\{stroke}\"/>",
      )
      if is_alias || is_reordered {
        // Offset labels away from the center intersection when curves cross so
        // upward and downward crossing edges never collide at (x1+x2)/2.
        let (lbl_x, lbl_y) = if y1 < y2 {
          (x2 - 86, y2 - 8)
        } else if y1 > y2 {
          (x1 + 86, y1 - 8)
        } else {
          ((x1 + x2) / 2, y1 - 8)
        }
        let lbl = if is_alias && is_reordered {
          "alias + reorder"
        } else if is_alias {
          "alias"
        } else {
          "reordered"
        }
        buf.write_string(
          "<text x=\"\{lbl_x}\" y=\"\{lbl_y}\" text-anchor=\"middle\" font-size=\"10.5\" font-weight=\"700\" fill=\"\{stroke}\">\{lbl}</text>",
        )
      }
    }
  }

  // 2. Draw red conflict curves for ambiguous columns competing for the same canonical field.
  for cname, idxs in ambiguous_canon {
    if right_y.get(cname) is Some(y2) {
      for idx in idxs {
        if left_y.get(idx) is Some(y1) {
          let x1 = left_x + box_w
          let x2 = right_x
          let cx1 = x1 + 115
          let cx2 = x2 - 115
          buf.write_string(
            "<path d=\"M \{x1} \{y1} C \{cx1} \{y1}, \{cx2} \{y2}, \{x2} \{y2}\" fill=\"none\" stroke=\"#e11d48\" stroke-width=\"3\" stroke-dasharray=\"5 3\"/>",
          )
          buf.write_string(
            "<circle cx=\"\{x1}\" cy=\"\{y1}\" r=\"4.5\" fill=\"#e11d48\"/>",
          )
          buf.write_string(
            "<circle cx=\"\{x2}\" cy=\"\{y2}\" r=\"4.5\" fill=\"#e11d48\"/>",
          )
        }
      }
      let mid_x = (left_x + box_w + right_x) / 2
      buf.write_string(
        "<text x=\"\{mid_x}\" y=\"\{y2 - 6}\" text-anchor=\"middle\" font-size=\"11\" font-weight=\"700\" fill=\"#e11d48\">CONFLICT (ambiguous)</text>",
      )
    }
  }

  // 3. Draw left input boxes.
  for pos, node in left_nodes {
    let (idx, raw, kind) = node
    let y = pad_top + pos * row_h
    let (stroke, tag) = match kind {
      "exact" => ("#059669", "exact")
      "alias" => ("#4f46e5", "alias")
      "ambiguous" => ("#e11d48", "conflict")
      "error" => ("#e11d48", "blocked")
      _ => ("#64748b", "extra")
    }
    buf.write_string(
      "<rect x=\"\{left_x}\" y=\"\{y}\" width=\"\{box_w}\" height=\"34\" rx=\"8\" fill=\"var(--card)\" stroke=\"\{stroke}\" stroke-width=\"1.6\"/>",
    )
    buf.write_string(
      "<text x=\"\{left_x + 10}\" y=\"\{y + 21}\" font-family=\"var(--mono)\" font-size=\"11.5\" font-weight=\"700\" fill=\"\{stroke}\">#\{idx + 1}</text>",
    )
    buf.write_string(
      "<text x=\"\{left_x + 42}\" y=\"\{y + 21}\" font-family=\"var(--mono)\" font-size=\"12\" fill=\"currentColor\">\{svg_label(raw, 20)}</text>",
    )
    buf.write_string(
      "<text x=\"\{left_x + box_w - 10}\" y=\"\{y + 21}\" text-anchor=\"end\" font-size=\"10.5\" font-weight=\"700\" fill=\"\{stroke}\">\{tag}</text>",
    )
  }

  // 4. Draw right canonical boxes.
  for pos, node in right_nodes {
    let (cname, req, status) = node
    let y = pad_top + pos * row_h
    let (stroke, dash, tag) = match status {
      "matched" => ("#059669", "", if req { "req" } else { "opt" })
      "ambiguous" => ("#e11d48", " stroke-dasharray=\"5 3\"", "AMBIGUOUS")
      "missing" => ("#e11d48", " stroke-dasharray=\"5 3\"", "MISSING")
      _ => ("#94a3b8", " stroke-dasharray=\"4 3\"", "opt (absent)")
    }
    buf.write_string(
      "<rect x=\"\{right_x}\" y=\"\{y}\" width=\"\{box_w}\" height=\"34\" rx=\"8\" fill=\"var(--card)\" stroke=\"\{stroke}\" stroke-width=\"1.6\"\{dash}/>",
    )
    buf.write_string(
      "<text x=\"\{right_x + 12}\" y=\"\{y + 21}\" font-family=\"var(--mono)\" font-size=\"12\" font-weight=\"600\" fill=\"currentColor\">\{svg_label(cname, 21)}</text>",
    )
    buf.write_string(
      "<text x=\"\{right_x + box_w - 10}\" y=\"\{y + 21}\" text-anchor=\"end\" font-size=\"10.5\" font-weight=\"700\" fill=\"\{stroke}\">\{tag}</text>",
    )
  }

  buf.write_string("</svg></div>")
  buf.write_string("<div class=\"legend\">")
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#059669\"></i>精确匹配</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#4f46e5\"></i>别名映射</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#d97706\"></i>顺序变化</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#e11d48\"></i>阻塞冲突 / 缺失</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#64748b\"></i>额外列 / 缺席可选列</span>",
  )
  buf.write_string("</div>")
  if left_truncated > 0 || right_truncated > 0 {
    buf.write_string(
      "<div class=\"note\">超宽表头保护：SVG 连线图仅展示前 \{html_max_svg_nodes} 个列节点（省略输入列 \{left_truncated} 个、规范列 \{right_truncated} 个）；完整映射请查阅下方数据表或 JSON 输出。</div>",
    )
  }
  buf.to_string()
}

///|
fn render_check_section(
  report : Report,
  header : Array[String]?,
  contract : Contract?,
) -> String {
  let mut blocking_count = 0
  let mut info_count = 0
  for issue in report.issues {
    if issue.blocking {
      blocking_count += 1
    } else {
      info_count += 1
    }
  }
  let buf = StringBuilder()
  buf.write_string("<div class=\"kpis\">")
  let status_cls = if report.compatible { "kpi-ok" } else { "kpi-bad" }
  let status_txt = if report.compatible { "PASS" } else { "BLOCKED" }
  buf.write_string(
    "<div class=\"kpi \{status_cls}\"><div class=\"kpi-label\">契约判定</div><div class=\"kpi-val\">\{status_txt}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi kpi-accent\"><div class=\"kpi-label\">已匹配规范列</div><div class=\"kpi-val\">\{report.mapping.length()}</div></div>",
  )
  let blk_cls = if blocking_count > 0 { "kpi-bad" } else { "kpi-ok" }
  buf.write_string(
    "<div class=\"kpi \{blk_cls}\"><div class=\"kpi-label\">阻塞错误</div><div class=\"kpi-val\">\{blocking_count}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi kpi-warn\"><div class=\"kpi-label\">允许提示</div><div class=\"kpi-val\">\{info_count}</div></div>",
  )
  buf.write_string("</div>")

  buf.write_string(
    "<section class=\"card\"><h2><span>列映射关系与冲突连线图（SVG）</span></h2>",
  )
  buf.write_string(render_mapping_svg(report, header, contract))
  buf.write_string("</section>")

  buf.write_string("<div class=\"grid-2\">")
  buf.write_string("<section class=\"card\"><h2>规范字段映射</h2>")
  if report.mapping.is_empty() {
    buf.write_string(
      "<div class=\"note\">未建立任何唯一规范列映射。</div>",
    )
  } else {
    buf.write_string(
      "<table><thead><tr><th>规范字段</th><th>实测列名</th><th>输入列位</th><th>方式</th></tr></thead><tbody>",
    )
    for b in report.mapping {
      let mode = if b.observed == b.name {
        "<span class=\"badge badge-ok\">exact</span>"
      } else {
        "<span class=\"badge badge-accent\">alias</span>"
      }
      buf.write_string(
        "<tr><td><code>\{escape_html(b.name)}</code></td><td><code>\{escape_html(b.observed)}</code></td><td>#\{b.index + 1}</td><td>\{mode}</td></tr>",
      )
    }
    buf.write_string("</tbody></table>")
  }
  buf.write_string("</section>")

  buf.write_string("<section class=\"card\"><h2>结构化诊断明细</h2>")
  if report.issues.is_empty() {
    buf.write_string(
      "<div class=\"note\">零诊断问题：表头与契约完全一致。</div>",
    )
  } else {
    buf.write_string(
      "<table><thead><tr><th>级别</th><th>诊断码</th><th>说明</th></tr></thead><tbody>",
    )
    for issue in report.issues {
      let sev = if issue.blocking {
        "<span class=\"badge badge-bad\">BLOCKING</span>"
      } else {
        "<span class=\"badge badge-warn\">INFO</span>"
      }
      buf.write_string(
        "<tr><td>\{sev}</td><td><code>\{escape_html(issue.code)}</code></td><td>\{escape_html(issue_human_summary(issue))}</td></tr>",
      )
    }
    buf.write_string("</tbody></table>")
  }
  buf.write_string("</section></div>")
  buf.to_string()
}

///|
/// Render a self-contained offline HTML5 report with a vector SVG column mapping
/// diagram for a single-file header check. Safe against HTML/SVG injection.
pub fn Report::format_html(
  self : Report,
  title~ : String = "ExportDrift Check Report",
  header~ : Array[String]? = None,
  contract~ : Contract? = None,
) -> String {
  let (badge_cls, badge_text, subtitle) = if self.compatible {
    (
      "badge-ok", "COMPATIBLE", "表头满足契约规则，可安全按下方映射导入下游流程",
    )
  } else {
    (
      "badge-bad", "DRIFT BLOCKED", "检测到阻塞性表头漂移或冲突，已阻止导入",
    )
  }
  html_document(
    title,
    subtitle,
    badge_cls,
    badge_text,
    render_check_section(self, header, contract),
  )
}

///|
fn render_donut_svg(
  compatible : Int32,
  incompatible : Int32,
  parse_errors : Int32,
  read_errors : Int32,
) -> String {
  let total = compatible + incompatible + parse_errors + read_errors
  let circ = 326.7256
  let ratio = if total > 0 {
    "\{compatible}/\{total} 兼容"
  } else {
    "未处理文件"
  }
  let pct = if total > 0 {
    format_one_decimal(compatible.to_double() * 100.0 / total.to_double()) + "%"
  } else {
    "暂无数据"
  }
  let buf = StringBuilder()
  buf.write_string(
    "<svg viewBox=\"0 0 156 156\" width=\"156\" height=\"156\" role=\"img\" aria-label=\"已处理文件通过率\">",
  )
  buf.write_string(
    "<circle cx=\"78\" cy=\"78\" r=\"52\" fill=\"none\" stroke=\"var(--border)\" stroke-width=\"18\"/>",
  )
  if total > 0 {
    let segs : Array[(Int32, String)] = [
      (compatible, "#059669"),
      (incompatible, "#e11d48"),
      (parse_errors, "#d97706"),
      (read_errors, "#7c3aed"),
    ]
    let mut offset = 0.0
    for seg in segs {
      let (count, color) = seg
      if count <= 0 {
        continue
      }
      let len = count.to_double() / total.to_double() * circ
      let dash = "\{format_one_decimal(len)} \{format_one_decimal(circ)}"
      let dash_off = format_one_decimal(offset)
      buf.write_string(
        "<circle cx=\"78\" cy=\"78\" r=\"52\" fill=\"none\" stroke=\"\{color}\" stroke-width=\"18\" stroke-dasharray=\"\{dash}\" stroke-dashoffset=\"-\{dash_off}\" transform=\"rotate(-90 78 78)\"/>",
      )
      offset += len
    }
  }
  buf.write_string(
    "<text x=\"78\" y=\"74\" text-anchor=\"middle\" font-size=\"20\" font-weight=\"800\" fill=\"currentColor\">\{pct}</text>",
  )
  buf.write_string(
    "<text x=\"78\" y=\"94\" text-anchor=\"middle\" font-size=\"11\" fill=\"currentColor\" opacity=\"0.65\">\{ratio}</text>",
  )
  buf.write_string("</svg>")
  buf.to_string()
}

///|
fn render_batch_section(report : BatchReport) -> String {
  let s = report.summary
  let m = report.metadata
  let buf = StringBuilder()

  buf.write_string("<div class=\"kpis\">")
  buf.write_string(
    "<div class=\"kpi kpi-accent\"><div class=\"kpi-label\">已选 / 发现文件</div><div class=\"kpi-val\">\{s.total_selected} / \{s.total_discovered}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi kpi-ok\"><div class=\"kpi-label\">兼容通过</div><div class=\"kpi-val\">\{s.compatible}</div></div>",
  )
  let inc_cls = if s.incompatible > 0 { "kpi-bad" } else { "kpi-ok" }
  buf.write_string(
    "<div class=\"kpi \{inc_cls}\"><div class=\"kpi-label\">契约不兼容</div><div class=\"kpi-val\">\{s.incompatible}</div></div>",
  )
  let pe_cls = if s.parse_errors > 0 { "kpi-warn" } else { "kpi-ok" }
  buf.write_string(
    "<div class=\"kpi \{pe_cls}\"><div class=\"kpi-label\">解析失败</div><div class=\"kpi-val\">\{s.parse_errors}</div></div>",
  )
  let re_cls = if s.read_errors + s.scan_errors > 0 {
    "kpi-bad"
  } else {
    "kpi-ok"
  }
  buf.write_string(
    "<div class=\"kpi \{re_cls}\"><div class=\"kpi-label\">读取 / 目录错误</div><div class=\"kpi-val\">\{s.read_errors} / \{s.scan_errors}</div></div>",
  )
  buf.write_string("</div>")

  buf.write_string("<section class=\"card\"><h2>已处理文件通过率</h2>")
  buf.write_string(
    "<div style=\"display:flex;flex-wrap:wrap;gap:24px;align-items:center\">",
  )
  buf.write_string(
    render_donut_svg(
      s.compatible,
      s.incompatible,
      s.parse_errors,
      s.read_errors,
    ),
  )
  buf.write_string("<div style=\"flex:1;min-width:260px\">")
  buf.write_string("<div class=\"legend\" style=\"margin-top:0\">")
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#059669\"></i>兼容 (\{s.compatible})</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#e11d48\"></i>不兼容 (\{s.incompatible})</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#d97706\"></i>解析失败 (\{s.parse_errors})</span>",
  )
  buf.write_string(
    "<span><i class=\"dot\" style=\"background:#7c3aed\"></i>读取失败 (\{s.read_errors})</span>",
  )
  buf.write_string(
    "</div><div class=\"legend\">通过率按已处理文件计算，含解析和读取失败的文件。目录故障单独统计。</div>",
  )
  if !s.complete {
    buf.write_string(
      "<div class=\"note\">巡检范围不完整，请勿将此比例视为全部文件的结果。</div>",
    )
  }
  buf.write_string("<div class=\"meta-bar\">")
  buf.write_string(
    "<span class=\"chip\">fingerprint: \{escape_html(m.contract_fingerprint)}</span>",
  )
  buf.write_string("<span class=\"chip\">mode: \{escape_html(m.mode)}</span>")
  buf.write_string("<span class=\"chip\">strict: \{m.policy.strict}</span>")
  buf.write_string(
    "<span class=\"chip\">scan_complete: \{s.scan_complete}</span>",
  )
  buf.write_string("<span class=\"chip\">complete: \{s.complete}</span>")
  buf.write_string("</div>")
  if s.empty_failed {
    let reason = match s.empty_reason {
      Some(r) => r
      None => "empty"
    }
    buf.write_string(
      "<div class=\"note\" style=\"border-color:var(--bad);color:var(--bad)\">空任务门禁触发（fail_on_empty=true）：原因 <code>\{escape_html(reason)}</code>，禁止零文件巡检误报通过。</div>",
    )
  }
  buf.write_string("</div></div></section>")

  if !report.scan_errors.is_empty() {
    buf.write_string(
      "<section class=\"card\" style=\"border-color:var(--bad)\"><h2><span>目录扫描故障（不完整范围）</span><span class=\"badge badge-bad\">\{report.scan_errors.length()} 处目录失败</span></h2>",
    )
    buf.write_string(
      "<table><thead><tr><th>相对目录</th><th>故障类型</th><th>原因</th></tr></thead><tbody>",
    )
    for se in report.scan_errors {
      buf.write_string(
        "<tr><td><code>\{escape_html(se.path)}</code></td><td><code>\{escape_html(se.kind)}</code></td><td>\{escape_html(se.error)}</td></tr>",
      )
    }
    buf.write_string("</tbody></table></section>")
  }

  buf.write_string(
    "<section class=\"card\" data-filter-box=\"batch\"><h2>文件级检查明细（可实时筛选）</h2>",
  )
  buf.write_string("<div class=\"toolbar\"><div class=\"filter-group\">")
  buf.write_string(
    "<button class=\"btn active\" type=\"button\" data-filter-btn=\"all\">全部 (\{report.results.length()})</button>",
  )
  let non_ok = s.incompatible + s.parse_errors + s.read_errors
  buf.write_string(
    "<button class=\"btn\" type=\"button\" data-filter-btn=\"issues\">仅异常 (\{non_ok})</button>",
  )
  buf.write_string(
    "<button class=\"btn\" type=\"button\" data-filter-btn=\"compatible\">兼容 (\{s.compatible})</button>",
  )
  buf.write_string(
    "<button class=\"btn\" type=\"button\" data-filter-btn=\"incompatible\">不兼容 (\{s.incompatible})</button>",
  )
  buf.write_string(
    "<button class=\"btn\" type=\"button\" data-filter-btn=\"parse_error\">解析失败 (\{s.parse_errors})</button>",
  )
  buf.write_string(
    "<button class=\"btn\" type=\"button\" data-filter-btn=\"read_error\">读取失败 (\{s.read_errors})</button>",
  )
  buf.write_string(
    "</div><input class=\"search\" type=\"search\" data-filter-search placeholder=\"按路径或错误关键字筛选...\"/></div>",
  )

  if report.results.is_empty() {
    buf.write_string(
      "<div class=\"note\">本次巡检未包含已处理文件。</div>",
    )
  } else {
    // Prioritize non-compatible items first if truncating huge batches.
    let ordered : Array[BatchFileResult] = []
    for item in report.results {
      if !(item.status is Compatible) {
        ordered.push(item)
      }
    }
    for item in report.results {
      if item.status is Compatible {
        ordered.push(item)
      }
    }
    let shown = if ordered.length() > html_max_batch_rows {
      html_max_batch_rows
    } else {
      ordered.length()
    }
    buf.write_string(
      "<table><thead><tr><th>状态</th><th>相对路径</th><th>摘要与展开诊断</th></tr></thead><tbody>",
    )
    for i = 0; i < shown; i = i + 1 {
      let item = ordered[i]
      let st = item.status.label()
      let badge_cls = match item.status {
        Compatible => "badge-ok"
        Incompatible => "badge-bad"
        ParseError => "badge-warn"
        ReadError => "badge-bad"
      }
      let summary_text = match item.status {
        Compatible =>
          match item.report {
            Some(rep) => "已映射 \{rep.mapping.length()} 个规范列"
            None => "兼容"
          }
        Incompatible =>
          match item.report {
            Some(rep) => {
              let codes = rep.issues
                .filter(fn(x) { x.blocking })
                .map(fn(x) { x.code })
              "阻塞: " + codes.join(", ")
            }
            None => "不兼容"
          }
        ParseError | ReadError =>
          match item.error {
            Some(msg) => msg
            None => st
          }
      }
      let hay = item.path + " " + st + " " + summary_text
      buf.write_string(
        "<tr data-filter-row data-status=\"\{st}\" data-haystack=\"\{escape_html(hay)}\">",
      )
      buf.write_string(
        "<td><span class=\"badge \{badge_cls}\">\{st}</span></td>",
      )
      buf.write_string("<td><code>\{escape_html(item.path)}</code></td><td>")
      buf.write_string(escape_html(summary_text))
      if item.report is Some(rep) &&
        (!rep.issues.is_empty() || !rep.mapping.is_empty()) {
        buf.write_string("<details><summary>查看列映射与诊断</summary>")
        for b in rep.mapping {
          buf.write_string(
            "<div><code>\{escape_html(b.name)}</code> ← <code>\{escape_html(b.observed)}</code> (#\{b.index + 1})</div>",
          )
        }
        for iss in rep.issues {
          let tag = if iss.blocking { "BLOCKING" } else { "INFO" }
          buf.write_string(
            "<div>[\{tag}] <code>\{escape_html(iss.code)}</code> \{escape_html(issue_human_summary(iss))}</div>",
          )
        }
        buf.write_string("</details>")
      }
      buf.write_string("</td></tr>")
    }
    buf.write_string("</tbody></table>")
    if ordered.length() > shown {
      buf.write_string(
        "<div class=\"note\">已优先展示全部异常文件并限制渲染前 \{shown} / \{ordered.length()} 行以保持页面流畅，完整列表请查阅 JSON 报告。</div>",
      )
    }
  }
  buf.write_string("</section>")
  buf.to_string()
}

///|
/// Render a self-contained offline HTML5 batch inspection dashboard with a vector
/// SVG status donut chart, privacy-safe metadata bar, scan-error alerts, and
/// live client-side filtering/search.
pub fn BatchReport::format_html(
  self : BatchReport,
  title~ : String = "ExportDrift Batch Inspection Report",
) -> String {
  let s = self.summary
  let (badge_cls, badge_text, subtitle) = if s.cancelled {
    (
      "badge-warn", "CANCELLED", "巡检被提前取消，未覆盖全部目标文件",
    )
  } else if !s.scan_complete {
    (
      "badge-bad", "INCOMPLETE SCAN", "存在目录读取失败，巡检覆盖范围不完整，禁止放行",
    )
  } else if s.empty_failed {
    (
      "badge-bad", "EMPTY BLOCKED", "筛选结果为空且启用了空任务保护",
    )
  } else if self.all_compatible() {
    (
      "badge-ok", "ALL COMPATIBLE", "全部文件完整通过契约检查，无扫描异常",
    )
  } else {
    (
      "badge-bad", "FAILURES FOUND", "检测到不兼容、解析失败或读取失败的文件",
    )
  }
  html_document(
    title,
    subtitle,
    badge_cls,
    badge_text,
    render_batch_section(self),
  )
}

///|
// Keep the original diagnostics available for exact comparisons with CLI output.
fn change_guidance(ch : ContractChange) -> (String, String) {
  match ch.kind {
    DelimiterChanged =>
      (
        "CSV 分隔符已改变", "同步更新导出和读取配置，用包含引号的样本复验。",
      )
    AllowExtraChanged =>
      (
        "额外列的接收规则已改变", "检查导出中是否含有契约未声明的列。",
      )
    EnforceOrderChanged =>
      (
        "列顺序的校验规则已改变", "检查按位置读取的程序，并验证乱序样本。",
      )
    FieldAdded =>
      (
        "新增字段", "核对旧文件能否提供该列，以及缺失时是否允许填入默认值。",
      )
    FieldRemoved =>
      (
        "移除字段", "确认下游已停止引用该列，并检查旧文件的额外列限制。",
      )
    FieldRenamed =>
      (
        "规范字段改名", "检查旧列名能否通过别名匹配，并更新下游字段引用。",
      )
    RenameCandidate =>
      (
        "疑似字段改名", "确认两列含义相同后，再将旧列名注册为新字段的别名。",
      )
    FieldOrderChanged =>
      (
        "字段顺序改变", "核对依赖列位置的导入逻辑，按新顺序试导入。",
      )
    RequiredChanged =>
      (
        "字段必填要求改变", "用缺少该列的文件验证新旧契约的处理结果。",
      )
    AliasAdded => {
      let alias_name = ch.new_value.unwrap_or("新增别名")
      let field = ch.fields.join("、")
      (
        "「\{field}」新增别名「\{alias_name}」",
        "检查文件是否同时含有「\{alias_name}」和「\{field}」或该字段的其他别名。若同时出现，多列会争用同一字段，请先消除冲突。",
      )
    }
    AliasRemoved =>
      (
        "移除字段别名", "检查仍在使用旧别名的文件，改为规范列名后复验。",
      )
    AliasReassigned =>
      (
        "同一列名改指其他字段", "核对新旧字段含义，避免将原有数据导入错误的列。",
      )
  }
}

///|
fn render_diff_section(diff : ContractDiff) -> String {
  let direction = match diff.summary.direction {
    ExistingExports => "用新契约检查旧文件"
    DownstreamConsumer => "用旧契约检查新文件"
  }
  let s = diff.summary
  let buf = StringBuilder()

  buf.write_string("<div class=\"kpis\">")
  buf.write_string(
    "<div class=\"kpi kpi-accent\"><div class=\"kpi-label\">评估方向</div><div class=\"kpi-val\" style=\"font-size:16px;padding-top:6px\">\{direction}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi\"><div class=\"kpi-label\">总变更数</div><div class=\"kpi-val\">\{s.total_changes}</div></div>",
  )
  let brk_cls = if s.breaking > 0 { "kpi-bad" } else { "kpi-ok" }
  buf.write_string(
    "<div class=\"kpi \{brk_cls}\"><div class=\"kpi-label\">破坏性变更</div><div class=\"kpi-val\">\{s.breaking}</div></div>",
  )
  let rev_cls = if s.manual_review > 0 { "kpi-warn" } else { "kpi-ok" }
  buf.write_string(
    "<div class=\"kpi \{rev_cls}\"><div class=\"kpi-label\">需人工确认</div><div class=\"kpi-val\">\{s.manual_review}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi kpi-ok\"><div class=\"kpi-label\">兼容变更</div><div class=\"kpi-val\">\{s.compatible}</div></div>",
  )
  buf.write_string("</div>")

  // Impact distribution SVG bar
  if s.total_changes > 0 {
    let total_d = s.total_changes.to_double()
    let bar_w = 800.0
    let w_brk = (s.breaking.to_double() / total_d * bar_w).to_int()
    let w_rev = (s.manual_review.to_double() / total_d * bar_w).to_int()
    let w_ok = 800 - w_brk - w_rev
    buf.write_string(
      "<section class=\"card\"><h2>影响级别分布（SVG）</h2><svg viewBox=\"0 0 800 26\" width=\"100%\" height=\"26\" style=\"border-radius:8px;overflow:hidden;display:block\">",
    )
    if w_brk > 0 {
      buf.write_string(
        "<rect x=\"0\" y=\"0\" width=\"\{w_brk}\" height=\"26\" fill=\"#e11d48\"/>",
      )
    }
    if w_rev > 0 {
      buf.write_string(
        "<rect x=\"\{w_brk}\" y=\"0\" width=\"\{w_rev}\" height=\"26\" fill=\"#d97706\"/>",
      )
    }
    if w_ok > 0 {
      buf.write_string(
        "<rect x=\"\{w_brk + w_rev}\" y=\"0\" width=\"\{w_ok}\" height=\"26\" fill=\"#059669\"/>",
      )
    }
    buf.write_string("</svg></section>")
  }

  buf.write_string(
    "<section class=\"card\" data-filter-box=\"diff\"><h2>结构化差异与迁移建议</h2>",
  )
  if diff.changes.is_empty() {
    buf.write_string(
      "<div class=\"note\">两份契约在结构与策略上完全等价，无任何差异。</div>",
    )
  } else {
    buf.write_string("<div class=\"toolbar\"><div class=\"filter-group\">")
    buf.write_string(
      "<button class=\"btn active\" type=\"button\" data-filter-btn=\"all\">全部 (\{s.total_changes})</button>",
    )
    buf.write_string(
      "<button class=\"btn\" type=\"button\" data-filter-btn=\"breaking\">破坏性变更 (\{s.breaking})</button>",
    )
    buf.write_string(
      "<button class=\"btn\" type=\"button\" data-filter-btn=\"manual_review\">需人工确认 (\{s.manual_review})</button>",
    )
    buf.write_string(
      "<button class=\"btn\" type=\"button\" data-filter-btn=\"compatible\">兼容变更 (\{s.compatible})</button>",
    )
    buf.write_string(
      "</div><input class=\"search\" type=\"search\" data-filter-search placeholder=\"筛选字段或变更原因...\"/></div>",
    )
    for ch in diff.changes {
      let sev = ch.impact.label()
      let badge_cls = match ch.impact {
        Breaking => "badge-bad"
        ManualReview => "badge-warn"
        Compatible => "badge-ok"
      }
      let (headline, advice) = change_guidance(ch)
      let impact = match ch.impact {
        Breaking => "破坏性变更"
        ManualReview => "需人工确认"
        Compatible => "兼容变更"
      }
      let hay = headline +
        " " +
        advice +
        " " +
        impact +
        " " +
        sev +
        " " +
        ch.kind.label() +
        " " +
        ch.fields.join(" ") +
        " " +
        ch.detail
      buf.write_string(
        "<div class=\"diff-item\" data-sev=\"\{sev}\" data-filter-row data-status=\"\{sev}\" data-haystack=\"\{escape_html(hay)}\">",
      )
      buf.write_string("<div class=\"diff-head\">")
      buf.write_string("<span class=\"badge \{badge_cls}\">\{impact}</span>")
      buf.write_string("<code>\{escape_html(ch.kind.label())}</code>")
      for f in ch.fields {
        buf.write_string("<span class=\"chip\">\{escape_html(f)}</span>")
      }
      match (ch.old_value, ch.new_value) {
        (Some(o), Some(n)) =>
          buf.write_string(
            "<span class=\"chip\">\{escape_html(o)} → \{escape_html(n)}</span>",
          )
        (Some(o), None) =>
          buf.write_string("<span class=\"chip\">-\{escape_html(o)}</span>")
        (None, Some(n)) =>
          buf.write_string("<span class=\"chip\">+\{escape_html(n)}</span>")
        (None, None) => ()
      }
      buf.write_string("</div><div>\{escape_html(headline)}</div>")
      buf.write_string(
        "<div class=\"diff-mig\">迁移建议：\{escape_html(advice)}</div><details><summary>查看原始诊断与建议</summary><p>\{escape_html(ch.detail)}</p><p>\{escape_html(ch.migration)}</p></details></div>",
      )
    }
  }
  buf.write_string("</section>")
  buf.to_string()
}

///|
/// Render a self-contained offline HTML5 contract diff report with an impact
/// breakdown bar, interactive severity filters, and per-change migration notes.
pub fn ContractDiff::format_html(
  self : ContractDiff,
  title~ : String = "ExportDrift Contract Diff Report",
) -> String {
  let (badge_cls, badge_text, subtitle) = match self.summary.overall_impact {
    Compatible =>
      (
        "badge-ok", "COMPATIBLE", "在当前评估方向下可安全升级，无破坏性变更",
      )
    ManualReview =>
      (
        "badge-warn", "MANUAL REVIEW", "存在潜在冲突或待确认变更，建议核对后再发布（--fail-on-review 将阻断）",
      )
    Breaking =>
      (
        "badge-bad", "BREAKING", "检测到破坏性契约变更，将阻断自动化流水线",
      )
  }
  html_document(
    title,
    subtitle,
    badge_cls,
    badge_text,
    render_diff_section(self),
  )
}

///|
fn render_binding_diff_section(diff : BindingDiff) -> String {
  let buf = StringBuilder()
  buf.write_string("<div class=\"kpis\">")
  let back_cls = if diff.backward_compatible { "kpi-ok" } else { "kpi-bad" }
  let back_txt = if diff.backward_compatible { "是" } else { "否" }
  let fwd_cls = if diff.forward_compatible { "kpi-ok" } else { "kpi-bad" }
  let fwd_txt = if diff.forward_compatible { "是" } else { "否" }
  buf.write_string(
    "<div class=\"kpi \{back_cls}\"><div class=\"kpi-label\">向后兼容</div><div class=\"kpi-val\">\{back_txt}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi \{fwd_cls}\"><div class=\"kpi-label\">向前兼容</div><div class=\"kpi-val\">\{fwd_txt}</div></div>",
  )
  buf.write_string(
    "<div class=\"kpi kpi-accent\"><div class=\"kpi-label\">绑定差异条目</div><div class=\"kpi-val\">\{diff.changes.length()}</div></div>",
  )
  buf.write_string("</div>")

  buf.write_string(
    "<section class=\"card\"><h2>双向规范字段绑定差异</h2>",
  )
  if diff.changes.is_empty() {
    buf.write_string(
      "<div class=\"note\">新旧契约在双向规范绑定语义上完全一致。</div>",
    )
  } else {
    buf.write_string(
      "<table><thead><tr><th>影响方向</th><th>变更码</th><th>字段 / 位置</th><th>旧值 → 新值</th></tr></thead><tbody>",
    )
    for ch in diff.changes {
      let (cls, label) = match (ch.breaks_backward, ch.breaks_forward) {
        (true, true) => ("badge-bad", "双向不兼容")
        (true, false) => ("badge-bad", "向后不兼容")
        (false, true) => ("badge-warn", "向前不兼容")
        _ => ("badge-ok", "兼容")
      }
      let loc = match (ch.before_index, ch.after_index) {
        (Some(i), Some(j)) if i != j => " (列 \{i + 1} → \{j + 1})"
        (Some(i), _) => " (列 \{i + 1})"
        (_, Some(j)) => " (列 \{j + 1})"
        _ => ""
      }
      let fname = if ch.name.is_empty() { "契约整体" } else { ch.name }
      buf.write_string(
        "<tr><td><span class=\"badge \{cls}\">\{label}</span></td><td><code>\{escape_html(ch.code)}</code></td><td><code>\{escape_html(fname)}</code>\{escape_html(loc)}</td><td><code>\{escape_html(ch.before.stringify())}</code> → <code>\{escape_html(ch.after.stringify())}</code></td></tr>",
      )
    }
    buf.write_string("</tbody></table>")
  }
  buf.write_string("</section>")
  buf.to_string()
}

///|
/// Render a self-contained offline HTML5 report for bidirectional binding diffs.
pub fn BindingDiff::format_html(
  self : BindingDiff,
  title~ : String = "ExportDrift Bidirectional Binding Diff",
) -> String {
  let (badge_cls, badge_text, subtitle) = match
    (self.backward_compatible, self.forward_compatible) {
    (true, true) =>
      ("badge-ok", "BIDIRECTIONAL OK", "新旧契约双向绑定完全兼容")
    (true, false) =>
      (
        "badge-warn", "BACKWARD ONLY", "向后兼容旧导出，但新契约导出不完全兼容旧消费者",
      )
    (false, _) =>
      (
        "badge-bad", "BACKWARD BREAKING", "存在向后不兼容的规范字段绑定变化",
      )
  }
  html_document(
    title,
    subtitle,
    badge_cls,
    badge_text,
    render_binding_diff_section(self),
  )
}

///|
fn render_csv_preview_table(csv : String, delimiter : Delimiter) -> String {
  let rows : Array[Array[String]] = []
  let parser = CsvStreamParser::new(delimiter)
  parser.feed(csv, eof=true, fn(_, _, fields) { rows.push(fields) }) catch {
    _ => return "<div class=\"note\">无法预览该 CSV 文本。</div>"
  }
  if rows.is_empty() {
    return "<div class=\"note\">空表格。</div>"
  }
  let buf = StringBuilder()
  buf.write_string("<table><thead><tr>")
  for cell in rows[0] {
    buf.write_string("<th><code>\{escape_html(cell)}</code></th>")
  }
  buf.write_string("</tr></thead><tbody>")
  for r = 1; r < rows.length(); r = r + 1 {
    buf.write_string("<tr>")
    for cell in rows[r] {
      buf.write_string("<td>\{escape_html(cell)}</td>")
    }
    buf.write_string("</tr>")
  }
  buf.write_string("</tbody></table>")
  buf.to_string()
}

///|
/// Generate a live, self-contained interactive showcase HTML page computed
/// directly by the ExportDrift core engine across all four workflows:
/// single-file SVG mapping & ambiguity blocking, batch failure isolation,
/// contract diff soundness, and streaming CSV normalization.
pub fn render_demo_html(
  title~ : String = "ExportDrift Interactive Showcase",
) -> String {
  let v1_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号","Payment ID"],"required":true},
    #|   {"name":"amount","aliases":["金额","Amount, CNY"],"required":true},
    #|   {"name":"settled_at","aliases":["入账日期"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let v2_json =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"transaction_id","aliases":["交易编号","Payment ID","order_id"],"required":true},
    #|   {"name":"amount","aliases":["金额","Amount, CNY"],"required":true},
    #|   {"name":"settled_at","aliases":["入账日期"],"required":true},
    #|   {"name":"note","aliases":["备注"],"required":false}
    #| ]}
  let prepared = try! PreparedContract::parse_strict(v1_json)
  let prepared_v2 = try! PreparedContract::parse_strict(v2_json)
  let contract = prepared.contract()

  let renamed_csv = "\"Amount, CNY\",交易编号,入账日期,Currency\n42.50,pay-001,2026-12-01,CNY\n88.00,pay-002,2026-12-02,CNY\n"
  let broken_csv = "交易编号,Payment ID,入账日期,Currency\npay-001,pay-001,2026-12-01,CNY\n"
  let renamed_hdr = try! parse_header(renamed_csv, Comma)
  let broken_hdr = try! parse_header(broken_csv, Comma)
  let renamed_rep = try! prepared.check_header_with_policy(
    renamed_hdr,
    CheckPolicy::strict(),
  )
  let broken_rep = try! prepared.check_header_with_policy(
    broken_hdr,
    CheckPolicy::strict(),
  )

  let batch_rep = try! prepared.check_batch_with_options(
    [
      "2026-12/payments-baseline.csv", "2026-12/payments-renamed.csv", "2026-12/payments-broken.csv",
      "2026-12/corrupted-quote.csv", "2026-12/non-utf8.csv",
    ],
    fn(path) {
      if path.has_suffix("baseline.csv") {
        Csv(
          "transaction_id,amount,settled_at,note\npay-001,42.50,2026-12-01,ok\n",
        )
      } else if path.has_suffix("renamed.csv") {
        Csv(renamed_csv)
      } else if path.has_suffix("broken.csv") {
        Csv(broken_csv)
      } else if path.has_suffix("corrupted-quote.csv") {
        Csv("\"transaction_id,amount\n1,2\n")
      } else {
        ReadFailure("invalid UTF-8 byte sequence")
      }
    },
    policy=CheckPolicy::strict(),
    scan_errors=[
      {
        path: "2026-12/restricted",
        kind: "directory_read_error",
        error: "EACCES: permission denied",
      },
    ],
    options={ fail_on_empty: true, mode: "full", },
  )

  let dir_diff = try! diff_contract_json(
    v1_json,
    v2_json,
    direction=ExistingExports,
  )
  let bind_diff = prepared.diff(prepared_v2)

  let norm_opts : NormalizeOptions = {
    ..NormalizeOptions::default(),
    extra_columns: Drop,
    output_delimiter: Some(Semicolon),
    defaults: Map([("note", "N/A")]),
  }
  let (normalized_csv, norm_stats) = try! prepared.normalize_csv(
    renamed_csv,
    options=norm_opts,
  )

  let body = StringBuilder()
  body.write_string("<nav class=\"tabs\" data-tabs=\"showcase\">")
  body.write_string(
    "<button class=\"btn active\" type=\"button\" data-tab-target=\"tab-check\">1. 表头映射与歧义拦截（SVG）</button>",
  )
  body.write_string(
    "<button class=\"btn\" type=\"button\" data-tab-target=\"tab-batch\">2. 批量巡检与故障隔离</button>",
  )
  body.write_string(
    "<button class=\"btn\" type=\"button\" data-tab-target=\"tab-diff\">3. 契约演进与双向绑定</button>",
  )
  body.write_string(
    "<button class=\"btn\" type=\"button\" data-tab-target=\"tab-norm\">4. 流式标准化前后对照</button>",
  )
  body.write_string("</nav>")

  // Tab 1: Check PASS vs BLOCKED sub-tabs
  body.write_string(
    "<div id=\"tab-check\" class=\"tab-panel\" data-tab-group=\"showcase\">",
  )
  body.write_string(
    "<div class=\"note\">以下两份真实合成样本均由 ExportDrift 核心库实时计算：上方可切换查看「合法中英文改名 + 乱序」与「多列争用同一字段 + 缺失必填列」的矢量 SVG 映射连线对比。</div>",
  )
  body.write_string(
    "<div class=\"tabs\" style=\"margin-top:12px\" data-tabs=\"check-case\">",
  )
  body.write_string(
    "<button class=\"btn active\" type=\"button\" data-tab-target=\"case-broken\">异常拦截：payments-broken.csv (BLOCKED)</button>",
  )
  body.write_string(
    "<button class=\"btn\" type=\"button\" data-tab-target=\"case-renamed\">合法改名：payments-renamed.csv (PASS)</button>",
  )
  body.write_string("</div>")
  body.write_string(
    "<div id=\"case-broken\" class=\"tab-panel\" data-tab-group=\"check-case\">",
  )
  body.write_string(
    render_check_section(broken_rep, Some(broken_hdr), Some(contract)),
  )
  body.write_string("</div>")
  body.write_string(
    "<div id=\"case-renamed\" class=\"tab-panel\" data-tab-group=\"check-case\" hidden>",
  )
  body.write_string(
    render_check_section(renamed_rep, Some(renamed_hdr), Some(contract)),
  )
  body.write_string("</div></div>")

  // Tab 2: Batch inspection
  body.write_string(
    "<div id=\"tab-batch\" class=\"tab-panel\" data-tab-group=\"showcase\" hidden>",
  )
  body.write_string(render_batch_section(batch_rep))
  body.write_string("</div>")

  // Tab 3: Contract diff + bidirectional bindings
  body.write_string(
    "<div id=\"tab-diff\" class=\"tab-panel\" data-tab-group=\"showcase\" hidden>",
  )
  body.write_string(render_diff_section(dir_diff))
  body.write_string(render_binding_diff_section(bind_diff))
  body.write_string("</div>")

  // Tab 4: Normalization before/after
  body.write_string(
    "<div id=\"tab-norm\" class=\"tab-panel\" data-tab-group=\"showcase\" hidden>",
  )
  body.write_string("<div class=\"kpis\">")
  body.write_string(
    "<div class=\"kpi kpi-accent\"><div class=\"kpi-label\">转换行数</div><div class=\"kpi-val\">\{norm_stats.data_rows}</div></div>",
  )
  body.write_string(
    "<div class=\"kpi kpi-ok\"><div class=\"kpi-label\">真实匹配列</div><div class=\"kpi-val\">\{norm_stats.mapped_columns}</div></div>",
  )
  body.write_string(
    "<div class=\"kpi kpi-warn\"><div class=\"kpi-label\">默认值填充列</div><div class=\"kpi-val\">\{norm_stats.defaulted_columns}</div></div>",
  )
  body.write_string(
    "<div class=\"kpi\"><div class=\"kpi-label\">已丢弃额外列</div><div class=\"kpi-val\">\{norm_stats.dropped_extra_columns}</div></div>",
  )
  body.write_string("</div><div class=\"grid-2\">")
  body.write_string(
    "<section class=\"card\"><h2><span>转换前：原始上游导出（comma）</span><span class=\"badge badge-warn\">乱序别名 + 额外列</span></h2>",
  )
  body.write_string(render_csv_preview_table(renamed_csv, Comma))
  body.write_string("</section>")
  body.write_string(
    "<section class=\"card\"><h2><span>转换后：标准化输出（\{escape_html(norm_stats.output_delimiter)}）</span><span class=\"badge badge-ok\">规范列序 + 默认值 note=N/A</span></h2>",
  )
  body.write_string(render_csv_preview_table(normalized_csv, Semicolon))
  body.write_string("</section></div></div>")

  html_document(
    title,
    "纯 MoonBit 实时驱动的 CSV 表头契约门禁、批量隔离、契约演进与标准化交互演练",
    "badge-accent",
    "INTERACTIVE DEMO",
    body.to_string(),
  )
}
