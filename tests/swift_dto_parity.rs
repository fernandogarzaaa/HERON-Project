//! The Mac app's stored fields and the core's exported wire schemas name the same JSON.
//!
//! `Models.swift` is parsed here (not a checked-in copy) so a new struct or a renamed
//! property fails this test until the schema, or the explicit exception list, is updated.

use std::collections::{BTreeMap, BTreeSet};

/// Swift property -> JSON name, when it is not the snake_case of the property.
const ALIAS: &[(&str, &str, &str)] = &[
    ("ScheduleRun", "startedAt", "ts"),
    ("ApprovalRequest", "alwaysRule", "always_rule"),
    ("ParkedApproval", "timestamp", "ts"),
    ("InboxItem", "timestamp", "ts"),
    ("Suggestion", "timestamp", "ts"),
    ("Suggestion", "cardClass", "class"),
    ("ScheduleItem", "tokens", "last_tokens"),
    ("TaskItem", "completedAt", "done_at"),
    // Only an automation has an outline.
    ("ScheduleItem", "hasSteps", "outline"),
    ("ScheduleDryRunStep", "stepID", "id"),
    ("ScheduleDryRunStep", "decision", "check"),
    ("AuditEntry", "timestamp", "ts"),
    ("EgressEntry", "timestamp", "ts"),
    ("Persona", "maxCharacters", "max"),
    ("ProviderStatus", "testedRange", "supported"),
    ("SignInStart", "url", "authorization_url"),
    ("CoreSettings", "allowSubscriptionUnattended", "allow_unattended_subscription"),
];

/// Stored on the Swift model, filled in the app, not a field of this struct's JSON object.
const CLIENT_ONLY: &[(&str, &str)] = &[
    ("ApprovalRequest", "outsideSource"),
    ("ApprovalRequest", "reason"),
    // Read out of `params`, which holds more than this.
    ("Suggestion", "brief"),
    ("TaskItem", "progress"),
    ("ScheduleItem", "heldReason"),
    ("ScheduleItem", "permissionsNote"),
    ("ScheduleDryRunStep", "id"),
    ("AuditEntry", "id"),
    ("ProviderStatus", "loginCommand"),
    ("ProviderStatus", "authKind"),
    ("ProviderStatus", "isActive"),
    ("CoreSettings", "connections"),
    ("CoreSettings", "awareness"),
    ("CoreSettings", "phoneConnected"),
];

/// Public structs in Models.swift that are not one JSON object.
/// A new struct must be added here or to the schema export.
const NOT_A_DIRECT_WIRE_OBJECT: &[&str] = &[
    // Folded out of the raw transcript or a text line, not a JSON object of their own.
    "ToolCallInfo",
    "SessionMessage",
    "SessionDetail",
    "CalendarEvent",
    // `conflict` is `{why, confirm}` on the wire and two strings on the model.
    "RunUndoResult",
    // Two fields of an approval, shown as one choice.
    "AlwaysSiteChoice",
    // Built by reading several keys of `GET /api/sources`, not one object.
    "ConnectionInfo",
    // Reshaped from the usage tuple `["model", prompt, completion, calls]`.
    "UsageDay",
    "UsageReport",
    // An entry of `attachments`: `data` is base64 there, and the kind and id are the app's own.
    "SharedItem",
];

fn camel_to_snake(name: &str) -> String {
    let name = name.replace("URL", "Url").replace("ID", "Id");
    let mut out = String::new();
    for (i, c) in name.chars().enumerate() {
        if c.is_uppercase() {
            if i > 0 {
                out.push('_');
            }
            out.extend(c.to_lowercase());
        } else {
            out.push(c);
        }
    }
    out
}

fn wire_name(swift_struct: &str, field: &str) -> String {
    ALIAS
        .iter()
        .find(|(ty, prop, _)| *ty == swift_struct && *prop == field)
        .map(|(_, _, wire)| (*wire).to_string())
        .unwrap_or_else(|| camel_to_snake(field))
}

/// Stored `public var` / `public let` of each top-level struct. A `{` on the declaration is a computed property.
fn swift_structs(source: &str) -> BTreeMap<String, BTreeSet<String>> {
    let mut structs = BTreeMap::new();
    let lines: Vec<&str> = source.lines().collect();
    let mut i = 0;
    while i < lines.len() {
        let line = lines[i];
        let Some(rest) = line.strip_prefix("public struct ") else {
            i += 1;
            continue;
        };
        let name = rest.split([':', ' ', '{']).next().unwrap_or("").trim().to_string();
        if name.is_empty() {
            i += 1;
            continue;
        }
        let mut depth = line.matches('{').count() as i32 - line.matches('}').count() as i32;
        let mut fields = BTreeSet::new();
        i += 1;
        while i < lines.len() && depth > 0 {
            let raw = lines[i];
            depth += raw.matches('{').count() as i32;
            depth -= raw.matches('}').count() as i32;
            let trimmed = raw.trim();
            if let Some(decl) = trimmed.strip_prefix("public var ").or_else(|| trimmed.strip_prefix("public let ")) {
                let observed = trimmed.split_once('{').is_some_and(|(_, rest)| {
                    let body = std::iter::once(rest).chain(lines[i + 1..].iter().copied()).map(str::trim).find(|s| !s.is_empty());
                    matches!(body.and_then(|s| s.split([' ', '{', '(']).next()), Some("willSet" | "didSet"))
                });
                if !trimmed.contains('{') || observed {
                    if let Some(name) = decl.split(':').next() {
                        let name = name.trim();
                        if !name.is_empty() && !name.contains(' ') {
                            fields.insert(name.to_string());
                        }
                    }
                }
            }
            i += 1;
        }
        structs.insert(name, fields);
    }
    structs
}

#[test]
fn observed_swift_properties_remain_part_of_the_wire_contract() {
    let fields = swift_structs(
        r#"public struct Example {
    public var off: Bool {
        didSet { update() }
    }
    public var count: Int = 0 { willSet { check(newValue) } }
    public var display: String { "Name" }
    public var empty: Bool {
        count == 0
    }
}"#,
    );
    assert_eq!(fields["Example"], BTreeSet::from(["off".to_owned(), "count".to_owned()]));
}

#[test]
fn swift_models_match_exported_wire_schemas() {
    let source = include_str!("../macos/HeronMac/Sources/HeronCore/Models.swift");
    let swift = swift_structs(source);
    let exported = heron::wire_schema::wire_fields();
    let mut problems = Vec::new();

    for (name, fields) in &swift {
        if NOT_A_DIRECT_WIRE_OBJECT.contains(&name.as_str()) {
            continue;
        }
        let Some(wire) = exported.get(name.as_str()) else {
            problems.push(format!("{name} is a public struct in Models.swift with no exported schema and no NOT_A_DIRECT_WIRE_OBJECT entry"));
            continue;
        };
        let mut expected = BTreeSet::new();
        for field in fields {
            if CLIENT_ONLY.iter().any(|(ty, prop)| ty == name && prop == field) {
                continue;
            }
            expected.insert(wire_name(name, field));
        }
        let actual: BTreeSet<String> = wire.keys().cloned().collect();
        for missing in expected.difference(&actual) {
            problems.push(format!("{name}.{missing} is on the Swift model and not in the exported schema"));
        }
        for extra in actual.difference(&expected) {
            problems.push(format!("{name}.{extra} is exported and has no Swift field"));
        }
    }
    for name in exported.keys() {
        if !swift.contains_key(*name) {
            problems.push(format!("exported schema {name} does not match a public struct in Models.swift"));
        }
    }
    for (ty, field) in CLIENT_ONLY {
        let Some(fields) = swift.get(*ty) else {
            problems.push(format!("CLIENT_ONLY {ty}.{field} names a struct Models.swift does not have"));
            continue;
        };
        if !fields.contains(*field) {
            problems.push(format!("CLIENT_ONLY {ty}.{field} is not a stored property"));
        }
    }
    assert!(problems.is_empty(), "wire drift:\n{}", problems.join("\n"));
}

#[test]
fn openapi_export_is_deterministic() {
    let once = heron::wire_schema::openapi_json();
    let twice = heron::wire_schema::openapi_json();
    assert_eq!(once, twice);
    assert!(once.contains("\"openapi\": \"3.0.3\""));
    assert!(once.contains("\"CoreState\""));
    assert!(once.contains("\"model_label\""));
}
