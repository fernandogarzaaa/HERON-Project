//! The apps HERON knows how to connect: where each service answers, and how the owner signs in.
//!
//! An entry is a well-known address and nothing more. No account, key or client id ships with HERON,
//! and nothing here is contacted until the owner connects it.

use serde::Serialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SignIn {
    /// The service's own sign-in page, in the browser.
    Browser,
    /// A key the owner makes in the service.
    Key,
    /// Nothing to sign in to.
    Open,
}

#[derive(Clone, Copy, Debug, Serialize)]
pub struct Entry {
    pub id: &'static str,
    pub name: &'static str,
    pub about: &'static str,
    pub category: &'static str,
    pub url: &'static str,
    pub sign_in: SignIn,
    /// Where the owner makes the key, for a service that takes one.
    pub key_url: &'static str,
    /// Looking something up asks only the owner's own account there. A public search service is not
    /// one of these: what is looked up reaches someone else, so it always asks.
    pub own_account: bool,
}

const fn app(id: &'static str, name: &'static str, category: &'static str, url: &'static str, about: &'static str) -> Entry {
    Entry { id, name, about, category, url, sign_in: SignIn::Browser, key_url: "", own_account: true }
}

const fn open(id: &'static str, name: &'static str, category: &'static str, url: &'static str, about: &'static str) -> Entry {
    Entry { id, name, about, category, url, sign_in: SignIn::Open, key_url: "", own_account: false }
}

pub const CATALOG: &[Entry] = &[
    app("notion", "Notion", "Work", "https://mcp.notion.com/mcp", "Search, read and write your pages and databases."),
    app("linear", "Linear", "Work", "https://mcp.linear.app/mcp", "Find, create and update issues and projects."),
    app("todoist", "Todoist", "Work", "https://ai.todoist.net/mcp", "See and change your tasks and projects."),
    app("monday", "monday.com", "Work", "https://mcp.monday.com/mcp", "Work with your boards, items and updates."),
    app("airtable", "Airtable", "Work", "https://mcp.airtable.com/mcp", "Read and update records in your bases."),
    app("miro", "Miro", "Work", "https://mcp.miro.com/", "Read your boards and add to them."),
    app("granola", "Granola", "Meetings", "https://mcp.granola.ai/mcp", "Search the notes from your meetings."),
    app("fireflies", "Fireflies", "Meetings", "https://api.fireflies.ai/mcp", "Search your meeting transcripts and summaries."),
    Entry {
        id: "github",
        name: "GitHub",
        about: "Read code, issues and pull requests, and act on them.",
        category: "Building",
        url: "https://api.githubcopilot.com/mcp/",
        sign_in: SignIn::Key,
        key_url: "https://github.com/settings/personal-access-tokens",
        own_account: true,
    },
    app("sentry", "Sentry", "Building", "https://mcp.sentry.dev/mcp", "Look into errors and issues in your apps."),
    app("vercel", "Vercel", "Building", "https://mcp.vercel.com", "Check your projects, deployments and logs."),
    app("netlify", "Netlify", "Building", "https://netlify-mcp.netlify.app/mcp", "Create, deploy and manage your sites."),
    app("supabase", "Supabase", "Building", "https://mcp.supabase.com/mcp", "Work with your databases and projects."),
    app("neon", "Neon", "Building", "https://mcp.neon.tech/mcp", "Work with your Postgres databases."),
    app("prisma", "Prisma", "Building", "https://mcp.prisma.io/mcp", "Manage your Prisma Postgres databases."),
    app("buildkite", "Buildkite", "Building", "https://mcp.buildkite.com/mcp", "Follow your builds and pipelines."),
    app("jam", "Jam", "Building", "https://mcp.jam.dev/mcp", "Read the bug reports you recorded."),
    app("canva", "Canva", "Design", "https://mcp.canva.com/mcp", "Find, make and export your designs."),
    app("webflow", "Webflow", "Design", "https://mcp.webflow.com/mcp", "Edit your sites, pages and collections."),
    app("gamma", "Gamma", "Design", "https://mcp.gamma.app/mcp", "Make presentations, documents and pages."),
    app("intercom", "Intercom", "Customers", "https://mcp.intercom.com/mcp", "Search your conversations and contacts."),
    app("close", "Close", "Customers", "https://mcp.close.com/mcp", "Work with your leads and deals."),
    app("stripe", "Stripe", "Money", "https://mcp.stripe.com", "Look up payments and customers, and make changes you approve."),
    app("paypal", "PayPal", "Money", "https://mcp.paypal.com/http", "Work with invoices, orders and transactions."),
    app("ramp", "Ramp", "Money", "https://ramp-mcp-remote.ramp.com/mcp", "Look into your company's spending."),
    open("huggingface", "Hugging Face", "Research", "https://huggingface.co/mcp", "Search public models, datasets and papers."),
    open("deepwiki", "DeepWiki", "Research", "https://mcp.deepwiki.com/mcp", "Ask questions about any public GitHub project."),
    open("exa", "Exa", "Research", "https://mcp.exa.ai/mcp", "Search the web for research."),
];

pub fn find(id: &str) -> Option<&'static Entry> {
    CATALOG.iter().find(|entry| entry.id == id)
}

/// The entry that answers at this address's host. A plugin names its apps by address, often an older
/// one at the same host.
pub fn for_url(raw: &str) -> Option<&'static Entry> {
    let host = |raw: &str| url::Url::parse(raw).ok().filter(|u| u.scheme() == "https").and_then(|u| u.host_str().map(str::to_ascii_lowercase));
    let wanted = host(raw)?;
    CATALOG.iter().find(|entry| host(entry.url).as_deref() == Some(wanted.as_str()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_entry_is_a_plain_https_address_with_a_name_of_its_own() {
        let mut seen = std::collections::HashSet::new();
        for entry in CATALOG {
            assert!(seen.insert(entry.id), "{} is listed twice", entry.id);
            assert!(super::super::valid_id(entry.id), "{}", entry.id);
            let url = super::super::check_endpoint(entry.url).unwrap_or_else(|e| panic!("{}: {e}", entry.id));
            assert_eq!(url.scheme(), "https", "{}", entry.id);
            assert!(!entry.about.is_empty() && entry.about.ends_with('.'), "{}", entry.id);
            assert_eq!(entry.sign_in == SignIn::Key, !entry.key_url.is_empty(), "{}", entry.id);
            assert!(!(entry.sign_in == SignIn::Open && entry.own_account), "{}: a service with no account has no own account", entry.id);
        }
        assert_eq!(for_url("https://mcp.sentry.dev/sse").unwrap().id, "sentry");
        assert!(for_url("https://mcp.sentry.dev.evil.example/mcp").is_none());
        assert!(for_url("http://mcp.sentry.dev/mcp").is_none());
    }
}
