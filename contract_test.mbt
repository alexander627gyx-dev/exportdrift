///|
test "snapshot creates a strict and round-trippable JSON contract" {
  let original = @exportdrift.snapshot_header(["记录", "amount"], Semicolon)
  let restored = @exportdrift.parse_contract(original.to_json().stringify())
  assert_eq(restored, original)
  assert_true(restored.enforce_order)
  assert_false(restored.allow_extra)
  assert_eq(restored.separator(), Semicolon)
}

///|
test "blank names and duplicate sample columns cannot form a contract" {
  assert_true(
    (Ok(@exportdrift.snapshot_header([" "], Comma)) catch { e => Err(e) })
    is Err(_),
  )
  assert_true(
    (Ok(@exportdrift.snapshot_header(["id", "id"], Comma)) catch {
      e => Err(e)
    })
    is Err(_),
  )
  assert_true(
    (Ok(@exportdrift.snapshot_header([], Comma)) catch { e => Err(e) })
    is Err(_),
  )
}

///|
test "duplicate aliases and version mismatches are rejected" {
  let original = @exportdrift.snapshot_header(["id", "amount"], Comma)
  let alias_collision = {
    ..original,
    columns: [
      { name: "id", aliases: ["amount"], required: true, },
      original.columns[1],
    ],
  }
  let old_version = { ..original, version: 2, }
  let bad_separator = { ..original, delimiter: "pipe", }
  assert_true((Ok(alias_collision.validate()) catch { e => Err(e) }) is Err(_))
  assert_true((Ok(old_version.validate()) catch { e => Err(e) }) is Err(_))
  assert_true((Ok(bad_separator.validate()) catch { e => Err(e) }) is Err(_))
  assert_true(
    (Ok(@exportdrift.parse_contract("{\"version\":1}")) catch { e => Err(e) })
    is Err(_),
  )
}
