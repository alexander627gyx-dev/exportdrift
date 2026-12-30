///|
priv struct DemoCliOptions {
  html_path : String
  title : String?
}

///|
fn parse_demo_args(rest : ArrayView[String]) -> DemoCliOptions raise CliError {
  let seen : Map[String, Bool] = Map([])
  let mut html_path = ""
  let mut title : String? = None
  let mut i = 0
  while i < rest.length() {
    let arg = rest[i]
    let (flag, inline_val) = split_option_token(arg)
    match flag {
      "--html" => {
        mark_unique_option(seen, flag)
        let (val, next_i) = take_option_value(rest, i, flag, inline_val)
        html_path = val
        i = next_i
        continue
      }
      "--title" => {
        mark_unique_option(seen, flag)
        let (val, next_i) = take_option_value(rest, i, flag, inline_val)
        title = Some(val)
        i = next_i
        continue
      }
      _ if arg.has_prefix("-") =>
        raise CliError("unknown option: \{Json(arg).stringify()}")
      _ =>
        raise CliError("unexpected argument for demo: \{Json(arg).stringify()}")
    }
  }
  guard !html_path.is_empty() else {
    raise CliError("demo requires --html <output.html>\n\{usage()}")
  }
  { html_path, title, }
}

///|
fn run_demo(opts : DemoCliOptions) -> Int32 raise {
  let html = match opts.title {
    Some(t) => @drift.render_demo_html(title=t)
    None => @drift.render_demo_html()
  }
  write_report_safely(opts.html_path, html)
  stdout(terminal_text("Wrote interactive HTML showcase to \{opts.html_path}"))
  0
}
