///|
test "CLI --html outputs atomic HTML reports for check, batch, diff, diff --both, and demo" {
  let dir = create_batch_dir("exportdrift-html-cli-")
  defer remove_dir_recursive(dir)

  // 1. check --html on compatible and incompatible exports; refuses overwrite.
  let check_ok_html = dir + "/check-ok.html"
  let ok_res = command(
    [
      "check", payments, "examples/payments-renamed.csv", "--html", check_ok_html,
    ],
    0,
  )
  assert_true(ok_res.stdout.contains("Compatible header"))
  let ok_content = read_utf8_file(check_ok_html)
  assert_true(ok_content.contains("COMPATIBLE"))
  assert_true(ok_content.contains("<svg "))
  assert_true(
    command(
      [
        "check", payments, "examples/payments-renamed.csv", "--html", check_ok_html,
      ],
      2,
    ).stderr.contains("already exists"),
  )

  let check_bad_html = dir + "/check-bad.html"
  let bad_res = command(
    [
      "check", payments, "examples/payments-broken.csv", "--html", check_bad_html,
    ],
    1,
  )
  assert_true(bad_res.stdout.contains("ambiguous_column"))
  let bad_content = read_utf8_file(check_bad_html)
  assert_true(bad_content.contains("DRIFT BLOCKED"))
  assert_true(bad_content.contains("CONFLICT (ambiguous)"))

  // 2. batch --out + --html simultaneously; rejects identical --out and --html; skips HTML on cancel.
  let batch_json = dir + "/batch.json"
  let batch_html = dir + "/batch.html"
  ignore(
    command(
      [
        "batch", payments, "examples", "--exclude-name", "*broken*", "--out", batch_json,
        "--html", batch_html, "--json",
      ],
      0,
    ),
  )
  assert_true(path_exists(batch_json))
  assert_true(read_utf8_file(batch_html).contains("ALL COMPATIBLE"))
  assert_true(
    command(
      ["batch", payments, "examples", "--out", batch_html, "--html", batch_html],
      2,
    ).stderr.contains("different files"),
  )

  // Cancelled batch must NOT publish --html.
  let cancelled_html = dir + "/cancelled.html"
  let cancel = @drift.CancellationToken::new()
  cancel.cancel()
  let cancel_opts = parse_batch_args([
    payments, "examples", "--html", cancelled_html,
  ])
  let cancel_code = run_batch_with_cancel(cancel_opts, cancel)
  assert_eq(cancel_code, 2)
  assert_false(path_exists(cancelled_html))

  // 3. diff --html and diff --both --html; rejects --out == --html.
  let diff_html = dir + "/diff.html"
  ignore(command(["diff", payments, payments, "--html", diff_html], 0))
  assert_true(read_utf8_file(diff_html).contains("COMPATIBLE"))
  let both_html = dir + "/diff-both.html"
  ignore(
    command(["diff", payments, payments, "--both", "--html", both_html], 0),
  )
  assert_true(read_utf8_file(both_html).contains("BIDIRECTIONAL OK"))
  assert_true(
    command(
      ["diff", payments, payments, "--out", diff_html, "--html", diff_html],
      2,
    ).stderr.contains("different files"),
  )

  // 4. demo --html [--title] + strict argument validation.
  let demo_html = dir + "/demo.html"
  let demo_res = command(
    ["demo", "--html", demo_html, "--title", "Custom Demo"],
    0,
  )
  assert_true(demo_res.stdout.contains(demo_html))
  let demo_content = read_utf8_file(demo_html)
  assert_true(demo_content.contains("Custom Demo"))
  assert_true(demo_content.contains("tab-check"))
  assert_true(demo_content.contains("tab-norm"))
  assert_true(
    command(["demo", "--html", demo_html], 2).stderr.contains("already exists"),
  )
  assert_true(command(["demo"], 2).stderr.contains("demo requires --html"))
  assert_true(
    command(["demo", "--unknown"], 2).stderr.contains("unknown option"),
  )
  assert_true(
    command(["demo", "extra.html"], 2).stderr.contains("unexpected argument"),
  )
  assert_true(command(["demo", "--html"], 2).stderr.contains("missing value"))
  assert_true(command(["--help"], 0).stdout.contains("exportdrift demo --html"))
}
