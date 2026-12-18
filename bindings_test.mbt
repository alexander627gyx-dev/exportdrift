///|
fn prepared_diff(
  source : @exportdrift.Contract,
) -> @exportdrift.PreparedContract raise {
  @exportdrift.PreparedContract::parse(source.to_json().stringify())
}

///|
test "column positions distinguish insertion, removal and alias reassignment" {
  let source = import_contract()
  let first = prepared_diff(source)
  let optional : @exportdrift.Column = {
    name: "new",
    aliases: [],
    required: false,
  }
  for pos in 0..<=source.columns.length() {
    let columns = source.columns.copy()
    columns.insert(pos, optional)
    let next = prepared_diff({ ..source, columns, })
    let added = first.diff(next).changes
    assert_eq(added.length(), 1)
    assert_eq(added[0].before_index, None)
    assert_eq(added[0].after_index, Some(pos))
    let removed = next.diff(first).changes[0]
    assert_eq(removed.before_index, Some(pos))
    assert_eq(removed.after_index, None)
  }
  source.columns[1].aliases.push("new")
  let next = prepared_diff(source)
  let change = first.diff(next).changes[0]
  assert_eq(change.before_index, Some(1))
  assert_eq(change.after_index, Some(1))
}

///|
test "directional changes ignore alias declaration order but keep canonical ownership" {
  let source = import_contract()
  let original = prepared_diff(source)
  source.columns[0] = {
    ..source.columns[0],
    aliases: ["记录编号", "Record ID"],
  }
  assert_true(original.diff(prepared_diff(source)).changes.is_empty())
  let renamed = { ..source, columns: source.columns.copy(), }
  renamed.columns[0] = {
    name: "key",
    aliases: ["id", "记录编号", "Record ID"],
    required: true,
  }
  let next = prepared_diff(renamed)
  assert_true(next.check_csv("id,amount").compatible)
  let diff = original.diff(next)
  assert_false(diff.backward_compatible)
  assert_false(diff.forward_compatible)
  assert_eq(diff.changes.map(c => c.code), ["column_removed", "column_added"])
  let format = original.diff(
    prepared_diff({ ..source, delimiter: "semicolon", }),
  )
  assert_eq(format.changes.map(c => c.code), ["delimiter"])
  assert_false(format.forward_compatible || format.backward_compatible)
}

///|
test "formerly allowed extras can collide with an added alias" {
  for allow_extra in [false, true] {
    let source = { ..import_contract(), allow_extra, }
    let original = prepared_diff(source)
    source.columns[0].aliases.push("new")
    let next = prepared_diff(source)
    let diff = original.diff(next)
    assert_eq(diff.backward_compatible, !allow_extra)
    assert_false(diff.forward_compatible)
    assert_eq(diff.changes[0].code, "alias_added")
    assert_eq(original.check_csv("id,amount,new").compatible, allow_extra)
    assert_false(next.check_csv("id,amount,new").compatible)
  }
}

///|
// A finite model with all distinct nonempty headers over four spellings.
// Duplicates cannot satisfy any contract. The fourth spelling represents extras.
fn sample_headers() -> Array[Array[String]] {
  let samples = []
  fn append_names(prefix : Array[String]) -> Unit {
    for name in ["a", "b", "x", "other"] {
      if !prefix.contains(name) {
        let header = prefix.copy()
        header.push(name)
        samples.push(header)
        append_names(header)
      }
    }
  }
  append_names([])
  samples
}

///|
fn accepts_all(
  source : Array[@exportdrift.Report],
  target : Array[@exportdrift.Report],
) -> Bool {
  for i, old in source {
    if old.compatible &&
      (
        !target[i].compatible ||
        old.mapping.any(binding => !target[i].mapping.contains(binding))
      ) {
      return false
    }
  }
  true
}

///|
test "diff agrees with actual acceptance and bindings for both upgrade directions" {
  let headers = sample_headers()
  assert_eq(headers.length(), 64)
  let cases = []
  let a : @exportdrift.Column = { name: "a", aliases: [], required: false, }
  let b : @exportdrift.Column = { name: "b", aliases: [], required: false, }
  let named = { ..a, aliases: ["x"], }
  for
    columns in [
      [a],
      [{ ..a, required: true, }],
      [named],
      [a, b],
      [b, a],
      [named, b],
      [a, { ..b, aliases: ["x"], }],
      [{ ..a, required: true, }, b],
    ] {
    for allow_extra in [false, true] {
      for enforce_order in [false, true] {
        let contract = prepared_diff({
          ..import_contract(),
          columns,
          allow_extra,
          enforce_order,
        })
        cases.push((contract, headers.map(h => contract.check_header(h))))
      }
    }
  }
  for i, first in cases {
    let (old, before) = first
    for j, second in cases {
      let (next, after) = second
      let diff = old.diff(next)
      assert_eq(
        diff.backward_compatible,
        accepts_all(before, after),
        msg="old \{i} -> new \{j}",
      )
      assert_eq(
        diff.forward_compatible,
        accepts_all(after, before),
        msg="new \{j} -> old \{i}",
      )
    }
  }
}
