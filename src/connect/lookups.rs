//! The look-ups each listed app may run without asking, once the owner switches that on.
//!
//! A service's own mark on a tool only says that it changes nothing. It does not say that nothing
//! leaves: a tool that opens an address, runs a query or searches the web can carry the conversation's
//! words to someone else. So a tool is listed here only after its description was read and it was seen
//! to search or read the owner's own account and nothing more, with no address, query language or
//! program to fill in, and with no key or password in what it returns. Every other tool asks, and so
//! does one a service adds later. A name here also needs the service's own mark.
//!
//! Names are from each service's documentation or source, read on 2026-12-24. An app with no list
//! (its service publishes no names) is not offered the switch.

pub fn of(app: &str) -> &'static [&'static str] {
    match app {
        "airtable" => &[
            "list_bases", "search_bases", "list_workspaces", "list_tables_for_base", "get_table_schema", "list_views_for_table",
            "list_records_for_table", "search_records", "search_candidate_linked_records", "list_pages_for_base", "get_page_layout",
            "list_records_for_page", "get_record_for_page", "get_form_schema", "list_permission_sets",
        ],
        "amplitude" => &[
            "search_amp_entities", "get_amplitude_context", "get_amplitude_charts",
        ],
        "buildkite" => &[
            "current_user", "user_token_organization", "list_clusters", "get_cluster", "list_cluster_queues", "get_cluster_queue", "list_builds",
            "get_build", "get_build_test_engine_runs", "wait_for_build", "get_build_failure_summary", "compare_builds", "get_job_concurrency",
            "search_logs", "tail_logs", "read_logs", "list_artifacts_for_build", "list_artifacts_for_job", "list_annotations",
            "list_test_suites_for_pipeline", "list_tests", "list_tests_for_build", "get_test", "list_test_runs", "get_test_run",
            "get_failed_executions", "slowest_executions_for_build", "read_execution_trace", "list_span_aggregate_scopes",
            "list_span_aggregate_scopes_for_build", "list_span_aggregate_names", "list_span_aggregate_names_for_build",
        ],
        "canva" => &[
            "search-designs", "get-design", "get-design-pages", "get-design-content", "list-comments", "list-replies", "list-folder-items",
            "search-folders", "search-brand-templates", "list-brand-kits", "get-brand-template-dataset", "get-design-dataset", "get-assets",
            "get-export-formats",
        ],
        "close" => &[
            "aggregate_objects", "customized_builtin_labels", "describe_fields", "fetch_agent_skill", "fetch_blackout_calendar", "fetch_call_task",
            "fetch_custom_object_type", "fetch_email", "fetch_invoice", "fetch_meeting", "fetch_meeting_transcript", "fetch_membership",
            "fetch_notification", "fetch_objects", "fetch_primary_inbox_view", "fetch_role", "fetch_smart_view", "fetch_sms", "find_activities",
            "find_agent_configs", "find_agent_skills", "find_blackout_calendars", "find_call_outcomes", "find_call_tasks",
            "find_contact_custom_fields", "find_contacts", "find_custom_activities", "find_custom_activity_instances", "find_custom_object_instances",
            "find_custom_object_types", "find_email_templates", "find_forms", "find_groups", "find_invoices", "find_lead_custom_fields",
            "find_lead_statuses", "find_leads", "find_meeting_outcomes", "find_memberships", "find_notes", "find_notifications", "find_opportunities",
            "find_opportunity_custom_fields", "find_phone_number_usage_summaries", "find_phone_numbers", "find_pipelines_and_opportunity_statuses",
            "find_scheduling_links", "find_smart_views", "find_sms_templates", "find_tasks", "find_voice_agents", "find_workflow_runs",
            "find_workflows", "get_ai_credit_usage", "get_billing_summary", "get_voice_agent_overview_report", "get_voice_agent_performance_report",
            "get_voice_agents", "list_membership_requests", "list_objects", "list_roles", "org_info", "org_users",
        ],
        "dovetail" => &[
            "search_workspace", "get_dovetail_projects", "get_project", "get_project_highlights",
        ],
        "fireflies" => &[
            "fireflies_search", "fireflies_get_transcripts", "fireflies_get_transcript", "fireflies_fetch", "fireflies_get_summary",
            "fireflies_get_analytics", "fireflies_list_channels", "fireflies_get_channel", "fireflies_get_soundbites",
            "fireflies_get_transcript_parts", "fireflies_get_user", "fireflies_get_usergroups", "fireflies_get_user_contacts",
            "fireflies_get_rule_executions",
        ],
        "gamma" => &[
            "get_gammas", "search_gammas", "read_gamma", "get_gamma_outline", "get_gamma_comments", "get_gamma_analytics", "get_gamma_card_analytics",
            "get_gamma_viewer_analytics", "get_gamma_viewer_detail_analytics", "get_folders",
        ],
        "github" => &[
            "get_me", "get_teams", "get_team_members", "issue_read", "list_issues", "list_issue_types", "list_issue_fields", "get_label",
            "list_label", "list_pull_requests", "pull_request_read", "list_commits", "get_commit", "list_branches", "list_tags", "get_tag",
            "list_releases", "get_latest_release", "get_release_by_tag", "get_repository_tree", "list_repository_collaborators", "actions_list",
            "get_code_scanning_alert", "list_code_scanning_alerts", "get_code_quality_finding", "list_code_quality_findings", "get_dependabot_alert",
            "list_dependabot_alerts", "get_discussion", "get_discussion_comments", "list_discussions", "list_discussion_categories",
            "list_notifications", "get_notification_details", "projects_get", "projects_list", "repository_ruleset_read", "custom_properties_read",
            "list_repository_security_advisories", "list_org_repository_security_advisories", "list_starred_repositories",
        ],
        "gitlab" => &[
            "get_project", "list_projects", "get_merge_request", "list_merge_requests",
        ],
        "granola" => &[
            "list_meeting_folders", "list_meetings", "get_meetings", "get_meeting_attachment", "get_meeting_transcript", "get_account_info",
        ],
        "intercom" => &[
            "search", "fetch", "search_conversations", "get_conversation", "search_contacts", "get_contact", "list_companies", "get_company",
            "list_articles", "search_articles", "get_article", "list_audiences", "list_admins", "list_teams",
        ],
        "jam" => &[
            "getDetails", "getUserEvents", "getMetadata", "getScreenshots", "getVideoTranscript", "getVideoChapters", "getFrames", "searchJams",
            "listMembers", "listFolders", "listRecordingLinkJams",
        ],
        "jotform" => &[
            "search", "fetch", "list_submissions", "get_signing_status",
        ],
        "miro" => &[
            "canvas_read_as_svg", "canvas_search", "content_search", "board_get_space", "content_item_list_roles", "space_list", "space_list_boards",
            "space_list_children", "blog_post_list", "table_get_latest_update_history", "comment_list_comments", "image_get_data", "user_who_am_i",
            "user_search_organization_users", "get_brand_context",
        ],
        "mixpanel" => &[
            "List-Experiments", "Get-Experiment", "List-Feature-Flags", "Get-Feature-Flag",
        ],
        "monday" => &[
            "get_board_info", "get_board_items_page", "get_board_activity", "board_insights", "get_column_type_info", "list_workspaces",
            "workspace_info", "read_docs", "get_user_context", "list_users_and_teams", "get_updates", "search", "get_monday_dev_sprints_boards",
            "get_sprints_metadata", "get_sprint_summary",
        ],
        "neon" => &[
            "list_organizations", "get_organization_spending_limit", "list_projects", "count_projects", "describe_project",
            "list_project_permissions", "list_project_members", "list_operations", "get_operation", "get_project_consumption",
            "get_branch_consumption", "list_branches", "get_branch", "get_default_branch", "describe_branch", "compare_database_schema",
            "list_postgres_databases", "get_postgres_database", "list_postgres_endpoints", "list_branch_computes", "get_postgres_endpoint",
            "describe_table_schema", "get_database_tables", "list_slow_queries", "list_snapshots", "get_snapshot_schedule",
            "list_auth_trusted_domains", "search", "fetch",
        ],
        "notion" => &[
            "notion-search", "notion-fetch", "notion-query-meeting-notes", "notion-memory-search", "notion-get-self", "notion-get-tool-access",
            "notion-list-private-pages", "notion-list-shared-pages", "notion-list-favorite-pages", "notion-list-recent-pages", "notion-get-teams",
            "notion-get-groups", "notion-get-users", "notion-get-comments", "notion-get-enabled-skills", "notion-search-agents",
        ],
        "paypal" => &[
            "list_invoices", "get_invoice", "get_order", "get_refund", "list_disputes", "get_dispute", "get_shipment_tracking",
            "show_product_details", "list_subscription_plans", "show_subscription_plan_details", "show_subscription_details", "get_merchant_insights",
        ],
        "prisma" => &[
            "fetch_workspace_details", "list_prisma_postgres_databases", "list_prisma_projects", "list_prisma_branches",
            "list_prisma_postgres_backups", "get_prisma_postgres_pitr_window", "introspect_database_schema", "get_database_schema",
            "get_prisma_postgres_query_insights", "list_object_store_buckets", "list_prisma_compute_apps", "list_prisma_compute_builds",
            "list_prisma_compute_deployments", "get_prisma_compute_deployment_logs", "get_prisma_composer_topology",
        ],
        "ramp" => &[
            "ramp_get_latest_sync", "ramp_get_sync_commit_failure_details", "ramp_get_sync_errors", "ramp_get_tracking_categories",
            "ramp_get_tracking_category_options", "ramp_get_agent_card_funds", "ramp_get_ai_token_spend_aggregates",
            "ramp_get_ai_token_spend_current_spend", "ramp_get_ai_token_spend_filter_options", "ramp_get_my_ai_token_spend_aggregates",
            "ramp_get_bills_for_approval", "ramp_get_reimbursements_for_approval", "ramp_get_requests_to_review", "ramp_accounts",
            "ramp_get_account_balance_history", "ramp_get_investment_account_balance", "ramp_get_managed_portfolio_account_balance",
            "ramp_get_ramp_business_account_balance", "ramp_get_treasury_balance_history", "ramp_get_wallet_transfer_details",
            "ramp_list_business_accounts", "ramp_list_treasury_accounts", "ramp_list_treasury_documents", "ramp_list_wallet_transfers",
            "ramp_get_bill_amount_summary", "ramp_get_bill_comments", "ramp_get_bill_details", "ramp_get_bill_history", "ramp_get_bill_metrics",
            "ramp_get_bill_status", "ramp_get_draft_bill_details", "ramp_get_recurring_bill", "ramp_get_rfx_vendor_responses",
            "ramp_get_vendor_agreement", "ramp_get_vendor_credits", "ramp_get_vendor_details", "ramp_get_vendor_document_bulk_status",
            "ramp_list_1099_vendors", "ramp_list_bills", "ramp_list_vendor_agreements", "ramp_list_vendor_contacts_by_payee", "ramp_search_bills",
            "ramp_search_vendors", "ramp_get_card_statement_balance",
        ],
        "sentry" => &[
            "find_organizations", "find_projects", "get_sentry_resource",
        ],
        "smartsheet" => &[
            "get_sheet_summary",
        ],
        "stripe" => &[
            "get_stripe_account_info", "get_balance_summary",
        ],
        "supabase" => &[
            "list_projects", "get_project", "list_organizations", "get_organization", "list_tables", "list_extensions", "list_migrations",
            "get_issues", "get_advisors", "get_project_url", "generate_typescript_types", "list_edge_functions", "list_branches",
            "list_storage_buckets", "get_storage_config", "list_notebooks", "get_notebook",
        ],
        "todoist" => &[
            "find-tasks", "find-tasks-by-date", "find-completed-tasks", "find-projects", "find-folders", "find-sections", "find-comments",
            "find-reminders", "find-labels", "find-filters", "find-project-collaborators", "find-activity", "get-productivity-stats",
            "get-project-health", "get-project-activity-stats", "get-workspace-insights", "get-overview", "user-info", "get-user-status",
            "list-workspaces", "search", "fetch",
        ],
        "vercel" => &[
            "get_deployment", "list_deployments", "get_deployment_build_logs", "list_deployment_events", "get_deployment_feature_flags",
            "list_deployment_files", "get_project_domain", "list_project_domains", "get_project_deployment_protection", "get_runtime_logs",
            "get_runtime_errors", "get_project_trace", "get_observability_configuration_projects", "get_auth_user", "list_team_members",
            "list_domains", "get_domain", "get_domain_config", "get_domain_project_domains", "get_domains_records_by_record_id", "get_records",
            "get_cert_by_id", "list_billing_charges", "list_toolbar_threads", "get_toolbar_thread", "get_rolling_release",
            "get_rolling_release_billing_status", "get_rolling_release_config", "list_promote_aliases", "list_agent_run_projects", "list_agent_runs",
            "get_agent_run", "get_agent_run_trace", "get_active_attack_status", "get_firewall_config", "list_team_firewall_configs",
            "get_team_firewall_config", "get_team_firewall_config_projects", "get_page_integrity_config", "list_page_integrity_items",
            "get_vercel_ci_invocation", "get_vercel_ci_invocation_logs", "get_vercel_ci_invocation_tree", "get_vercel_ci_job_definition",
            "get_vercel_ci_job_run", "get_vercel_ci_job_run_logs", "get_vercel_ci_task_logs", "get_vercel_ci_task_run_logs",
            "list_vercel_ci_invocation_attempts", "list_vercel_ci_invocations", "list_vercel_ci_job_definitions", "list_vercel_ci_job_runs",
            "list_vercel_ci_task_definitions", "list_vercel_ci_task_runs", "list_access_groups", "list_access_group_members",
            "list_access_group_projects", "read_access_group", "read_access_group_project", "list_bulk_redirects", "list_bulk_redirect_versions",
            "list_project_route_versions", "get_microfrontends_config", "get_microfrontends_config_for_project", "list_microfrontends_group_projects",
            "count_pageviews", "count_events", "aggregate_pageviews", "aggregate_events", "get_web_analytics",
        ],
        "webflow" => &[
            "data_sites_read_tool", "data_forms_read_tool", "data_analyze_tool",
        ],
        _ => &[],
    }
}

#[cfg(test)]
mod tests {
    use super::super::catalog::{find, CATALOG};
    use super::*;

    #[test]
    fn only_look_ups_are_listed_and_only_for_an_account_of_the_owners() {
        for entry in CATALOG {
            let list = of(entry.id);
            assert!(entry.own_account || list.is_empty(), "{}", entry.id);
            assert_eq!(list.iter().collect::<std::collections::HashSet<_>>().len(), list.len(), "{}", entry.id);
            for tool in list {
                assert!(crate::mcp::tool_name_ok(tool), "{tool}");
                let words: Vec<String> = tool.split(['_', '-']).map(str::to_lowercase).collect();
                assert_ne!(words[0], "run", "{}: {tool}", entry.id);
                for never in ["create", "update", "delete", "send", "write", "execute", "sql", "url", "web", "secret", "key", "token"] {
                    // These name what is counted, and return no token and change nothing.
                    let fine = ["ramp_get_ai_token", "ramp_get_my_ai_token", "user_token_organization", "get_project_url", "get_web_analytics", "table_get_latest_update_history"].iter().any(|known| tool.starts_with(known));
                    assert!(fine || !words.iter().any(|w| w == never), "{}: {tool}", entry.id);
                }
            }
        }
        assert!(find("linear").is_some() && of("linear").is_empty());
    }
}
