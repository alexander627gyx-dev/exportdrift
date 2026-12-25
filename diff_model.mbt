///|
/// Compatibility evaluation direction when comparing an old contract with a new one.
/// - `ExistingExports`: checks whether CSV files valid under the old contract
///   remain accepted by the new contract (backward compatibility for existing producers).
/// - `DownstreamConsumer`: checks whether CSV files valid under the new contract
///   remain accepted by a consumer still validating against the old contract.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum CompatibilityDirection {
  ExistingExports
  DownstreamConsumer
}

///|
pub extend CompatibilityDirection with Eq::{equal, not_equal}

///|
pub extend CompatibilityDirection with @debug.Debug::{to_repr}

///|
pub extend CompatibilityDirection with ToJson::{to_json}

///|
pub extend CompatibilityDirection with @json.FromJson::{from_json}

///|
pub fn CompatibilityDirection::label(self : CompatibilityDirection) -> String {
  match self {
    ExistingExports => "existing_exports"
    DownstreamConsumer => "downstream_consumer"
  }
}

///|
/// Severity / compatibility classification for a contract change.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ChangeImpact {
  Compatible
  ManualReview
  Breaking
}

///|
pub extend ChangeImpact with Eq::{equal, not_equal}

///|
pub extend ChangeImpact with @debug.Debug::{to_repr}

///|
pub extend ChangeImpact with ToJson::{to_json}

///|
pub extend ChangeImpact with @json.FromJson::{from_json}

///|
pub fn ChangeImpact::label(self : ChangeImpact) -> String {
  match self {
    Compatible => "compatible"
    ManualReview => "manual_review"
    Breaking => "breaking"
  }
}

///|
/// Structured category of a detected difference between two contracts.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) enum ChangeKind {
  DelimiterChanged
  AllowExtraChanged
  EnforceOrderChanged
  FieldAdded
  FieldRemoved
  FieldRenamed
  RenameCandidate
  FieldOrderChanged
  RequiredChanged
  AliasAdded
  AliasRemoved
  AliasReassigned
}

///|
pub extend ChangeKind with Eq::{equal, not_equal}

///|
pub extend ChangeKind with @debug.Debug::{to_repr}

///|
pub extend ChangeKind with ToJson::{to_json}

///|
pub extend ChangeKind with @json.FromJson::{from_json}

///|
pub fn ChangeKind::label(self : ChangeKind) -> String {
  match self {
    DelimiterChanged => "delimiter_changed"
    AllowExtraChanged => "allow_extra_changed"
    EnforceOrderChanged => "enforce_order_changed"
    FieldAdded => "field_added"
    FieldRemoved => "field_removed"
    FieldRenamed => "field_renamed"
    RenameCandidate => "rename_candidate"
    FieldOrderChanged => "field_order_changed"
    RequiredChanged => "required_changed"
    AliasAdded => "alias_added"
    AliasRemoved => "alias_removed"
    AliasReassigned => "alias_reassigned"
  }
}

///|
/// One structured change item with impact classification, reason, and migration guidance.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContractChange {
  kind : ChangeKind
  impact : ChangeImpact
  fields : Array[String]
  detail : String
  migration : String
  old_value : String?
  new_value : String?
}

///|
pub extend ContractChange with Eq::{equal, not_equal}

///|
pub extend ContractChange with @debug.Debug::{to_repr}

///|
pub extend ContractChange with ToJson::{to_json}

///|
pub extend ContractChange with @json.FromJson::{from_json}

///|
/// Summary counts and overall verdict for a contract diff.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct DiffSummary {
  direction : CompatibilityDirection
  overall_impact : ChangeImpact
  breaking : Int32
  manual_review : Int32
  compatible : Int32
  total_changes : Int32
}

///|
pub extend DiffSummary with Eq::{equal, not_equal}

///|
pub extend DiffSummary with @debug.Debug::{to_repr}

///|
pub extend DiffSummary with ToJson::{to_json}

///|
pub extend DiffSummary with @json.FromJson::{from_json}

///|
/// Complete deterministic diff between two validated contracts.
#derive(Eq, Debug, ToJson, FromJson)
pub(all) struct ContractDiff {
  summary : DiffSummary
  changes : Array[ContractChange]
}

///|
pub extend ContractDiff with Eq::{equal, not_equal}

///|
pub extend ContractDiff with @debug.Debug::{to_repr}

///|
pub extend ContractDiff with ToJson::{to_json}

///|
pub extend ContractDiff with @json.FromJson::{from_json}

///|
pub fn ContractDiff::is_breaking(self : ContractDiff) -> Bool {
  self.summary.breaking > 0
}

///|
pub fn ContractDiff::needs_review(self : ContractDiff) -> Bool {
  self.summary.manual_review > 0
}

///|
/// Render a deterministic human-readable contract diff report.
pub fn ContractDiff::format_text(self : ContractDiff) -> String {
  let s = self.summary
  let buf = StringBuilder()
  let headline = match s.overall_impact {
    Compatible => "Contract diff: COMPATIBLE"
    ManualReview => "Contract diff: MANUAL REVIEW REQUIRED"
    Breaking => "Contract diff: BREAKING"
  }
  buf.write_string("\{headline} (direction: \{s.direction.label()})\n")
  buf.write_string(
    "Summary: total=\{s.total_changes}, breaking=\{s.breaking}, manual_review=\{s.manual_review}, compatible=\{s.compatible}",
  )
  for change in self.changes {
    let tag = match change.impact {
      Breaking => "BREAKING"
      ManualReview => "REVIEW"
      Compatible => "COMPATIBLE"
    }
    buf.write_string(
      "\n- [\{tag}][\{change.kind.label()}] \{report_line(change.detail)}",
    )
    if !change.fields.is_empty() {
      buf.write_string("\n  fields: " + report_line(change.fields.join(", ")))
    }
    buf.write_string("\n  migration: \{report_line(change.migration)}")
  }
  buf.to_string()
}
