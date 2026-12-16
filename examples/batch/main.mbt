///|
// One supplier sends the same fields under several agreed names. Parse the
// contract once, then use the mapping only when the report allows import.
fn import_decisions() -> Array[String] raise {
  let schema =
    #|{"version":1,"delimiter":"comma","allow_extra":true,"enforce_order":false,
    #| "columns":[
    #|   {"name":"id","aliases":["交易编号"],"required":true},
    #|   {"name":"amount","aliases":["金额"],"required":true}
    #| ]}
  let prepared = @drift.PreparedContract::parse(schema)
  let exports = [
    ("baseline", "id,amount\nP01,120"),
    ("malformed", "\"id,amount"),
    ("renamed", "金额,交易编号,备注\n120,P01,已入账"),
    ("ambiguous", "id,交易编号,amount\nP01,P02,120"),
    ("missing", "交易编号\nP01"),
  ]
  let decisions = []
  for sample in exports {
    let (label, csv) = sample
    let report = prepared.check_csv(csv) catch {
      error => {
        decisions.push("\{label}: skip \{error.description()}")
        continue
      }
    }
    if report.compatible {
      let bindings = report.mapping.map(b => "\{b.name}=\{b.index}")
      decisions.push("\{label}: import \{bindings.join(", ")}")
    } else {
      let reasons = report.issues.filter(i => i.blocking).map(i => i.code)
      decisions.push("\{label}: skip \{reasons.join(", ")}")
    }
  }
  decisions
}

///|
fn main {
  let decisions = try! import_decisions()
  println(decisions.join("\n"))
}

///|
test "the example only imports exports with unambiguous required fields" {
  assert_eq(import_decisions(), [
    "baseline: import id=0, amount=1", "malformed: skip the CSV header has an unclosed quote",
    "renamed: import id=1, amount=0", "ambiguous: skip ambiguous_column", "missing: skip missing_required",
  ])
}
