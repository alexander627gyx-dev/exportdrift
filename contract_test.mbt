///|
test "snapshot creates a strict and round-trippable JSON contract" {
  let original = snapshot_header(["记录", "amount"], Semicolon)
  let restored = parse_contract(original.to_json().stringify())
  assert_eq(restored, original)
  assert_true(restored.enforce_order)
  assert_false(restored.allow_extra)
  assert_eq(restored.separator(), Semicolon)
}

///|
test "blank names and duplicate sample columns cannot form a contract" {
  assert_true((try? snapshot_header([" "], Comma)) is Err(_))
  assert_true((try? snapshot_header(["id", "id"], Comma)) is Err(_))
  assert_true((try? snapshot_header([], Comma)) is Err(_))
}

///|
test "duplicate aliases and version mismatches are rejected" {
  let original = snapshot_header(["id", "amount"], Comma)
  let alias_collision = {
    ..original,
    columns: [{ name: "id", aliases: ["amount"], required: true }, original.columns[1]],
  }
  assert_true((try? alias_collision.validate()) is Err(_))
  assert_true((try? { ..original, version: 2 }.validate()) is Err(_))
  assert_true((try? { ..original, delimiter: "pipe" }.validate()) is Err(_))
  assert_true((try? parse_contract("{\"version\":1}")) is Err(_))
}
