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
    /// The site that signs the owner in, where that is not the service's own.
    #[serde(skip)]
    pub sign_in_site: &'static str,
}

impl Entry {
    /// Whether look-ups there may run without asking, if the owner says so.
    pub fn offers_lookups(&self) -> bool {
        self.own_account && !super::lookups::of(self.id).is_empty()
    }

    /// The sites this service answers and signs in at.
    fn sites(&self) -> impl Iterator<Item = String> {
        [super::site::of_url(self.url), Some(self.sign_in_site.to_string())].into_iter().flatten().filter(|site| !site.is_empty())
    }
}

const fn app(id: &'static str, name: &'static str, category: &'static str, url: &'static str, about: &'static str) -> Entry {
    Entry { id, name, about, category, url, sign_in: SignIn::Browser, key_url: "", own_account: true, sign_in_site: "" }
}

const fn open(id: &'static str, name: &'static str, category: &'static str, url: &'static str, about: &'static str) -> Entry {
    Entry { id, name, about, category, url, sign_in: SignIn::Open, key_url: "", own_account: false, sign_in_site: "" }
}

pub const CATALOG: &[Entry] = &[
    app("notion", "Notion", "Work", "https://mcp.notion.com/mcp", "Search, read and write your pages and databases."),
    app("clickup", "ClickUp", "Work", "https://mcp.clickup.com/mcp", "Find tasks and documents, or update a project."),
    app("atlassian", "Atlassian Rovo", "Work", "https://mcp.atlassian.com/v2/mcp", "Search Jira issues and Confluence pages, or update your work."),
    app("linear", "Linear", "Work", "https://mcp.linear.app/mcp", "Find, create and update issues and projects."),
    Entry { sign_in_site: "todoist.com", ..app("todoist", "Todoist", "Work", "https://ai.todoist.net/mcp", "See and change your tasks and projects.") },
    app("monday", "monday.com", "Work", "https://mcp.monday.com/mcp", "Work with your boards, items and updates."),
    app("airtable", "Airtable", "Work", "https://mcp.airtable.com/mcp", "Read and update records in your bases."),
    app("miro", "Miro", "Work", "https://mcp.miro.com/", "Read your boards and add to them."),
    app("basecamp", "Basecamp", "Work", "https://mcp.basecamp.com/mcp", "Find projects and to-dos. Choose read-only access at sign-in to prevent changes."),
    app("coda", "Coda", "Work", "https://coda.io/apis/mcp", "Find docs and tables. Your plan and role can limit what you can read."),
    Entry {
        id: "smartsheet",
        name: "Smartsheet (US)",
        about: "Read sheet summaries with an API token on a Business or Enterprise plan.",
        category: "Work",
        url: "https://mcp.smartsheet.com",
        sign_in: SignIn::Key,
        key_url: "https://help.smartsheet.com/articles/2482389-generate-API-key",
        own_account: true,
        sign_in_site: "",
    },
    app("craft", "Craft", "Files", "https://mcp.craft.do/my/mcp", "Find documents in the Craft space you choose."),
    app("pcloud", "pCloud", "Files", "https://mcp.pcloud.com/mcp", "Find and organize files. File contents are unavailable."),
    app("egnyte", "Egnyte", "Files", "https://mcp-server.egnyte.com/mcp", "Find files after your administrator enables access."),
    app("lucid", "Lucid (read-only)", "Files", "https://mcp.lucid.app/mcp/readonly", "Search and read diagrams without making changes."),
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
        sign_in_site: "",
    },
    app("gitlab", "GitLab", "Building", "https://gitlab.com/api/v4/mcp", "Find projects and review merge requests on GitLab.com."),
    app("sentry", "Sentry", "Building", "https://mcp.sentry.dev/mcp", "Look into errors and issues in your apps."),
    app("vercel", "Vercel", "Building", "https://mcp.vercel.com", "Check your projects, deployments and logs."),
    app("netlify", "Netlify", "Building", "https://mcp.netlify.com/mcp", "Create, deploy and manage your sites."),
    app("supabase", "Supabase", "Building", "https://mcp.supabase.com/mcp", "Work with your databases and projects."),
    app("neon", "Neon", "Building", "https://mcp.neon.tech/mcp", "Work with your Postgres databases."),
    app("prisma", "Prisma", "Building", "https://mcp.prisma.io/mcp", "Manage your Prisma Postgres databases."),
    app("buildkite", "Buildkite", "Building", "https://mcp.buildkite.com/mcp", "Follow your builds and pipelines."),
    app("jam", "Jam", "Building", "https://mcp.jam.dev/mcp", "Read the bug reports you recorded."),
    app("canva", "Canva", "Design", "https://mcp.canva.com/mcp", "Find, make and export your designs."),
    app("webflow", "Webflow", "Design", "https://mcp.webflow.com/mcp", "Edit your sites, pages and collections."),
    app("gamma", "Gamma", "Design", "https://mcp.gamma.app/mcp", "Make presentations, documents and pages."),
    app("attio", "Attio", "Customers", "https://mcp.attio.com/mcp", "Look up people and companies in your CRM, or update a record."),
    app("helpscout", "Help Scout", "Customers", "https://mcp.helpscout.net/mcp", "Find a customer, a support conversation or a help article."),
    app("posthog", "PostHog", "Customers", "https://mcp.posthog.com/mcp", "Ask for read-only product insights and feature flags. PostHog usage charges may apply."),
    app("intercom", "Intercom", "Customers", "https://mcp.intercom.com/mcp", "Search your conversations and contacts."),
    app("close", "Close", "Customers", "https://mcp.close.com/mcp", "Work with your leads and deals."),
    app("jotform", "Jotform", "Customers", "https://mcp.jotform.com", "Find forms, review submissions and check signing status."),
    Entry {
        id: "dovetail",
        name: "Dovetail",
        about: "Search research projects and highlights with a 30-day access token.",
        category: "Customers",
        url: "https://dovetail.com/api/mcp",
        sign_in: SignIn::Key,
        key_url: "https://developers.dovetail.com/docs/authorization",
        own_account: true,
        sign_in_site: "",
    },
    app("brevo-contacts", "Brevo Contacts", "Customers", "https://mcp.brevo.com/v1/brevo_contacts/mcp", "Work with your Brevo contacts and lists only."),
    app("amplitude", "Amplitude (US)", "Customers", "https://mcp.amplitude.com/mcp", "Find charts and explore your product analytics."),
    app("mixpanel", "Mixpanel (US)", "Customers", "https://mcp.mixpanel.com/mcp", "Check experiments and feature flags."),
    app("stripe", "Stripe", "Money", "https://mcp.stripe.com", "Look up payments and customers, and make changes you approve."),
    app("paypal", "PayPal", "Money", "https://mcp.paypal.com/http", "Work with invoices, orders and transactions."),
    app("ramp", "Ramp", "Money", "https://mcp.ramp.com/mcp", "Look into your company's spending."),
    open("huggingface", "Hugging Face", "Research", "https://huggingface.co/mcp", "Search public models, datasets and papers."),
    open("microsoft-learn", "Microsoft Learn", "Developer docs", "https://learn.microsoft.com/api/mcp", "Search Microsoft documentation for Azure, .NET and other products."),
    open("openai-docs", "OpenAI Docs", "Developer docs", "https://developers.openai.com/mcp", "Check the OpenAI API reference and developer guides."),
    open("aws-knowledge", "AWS Knowledge", "Developer docs", "https://knowledge-mcp.global.api.aws", "Find Amazon Web Services documentation and code examples."),
    open("cloudflare-docs", "Cloudflare Docs", "Developer docs", "https://docs.mcp.cloudflare.com/mcp", "Check the guides for Workers, R2 and other Cloudflare services."),
    open("twilio-docs", "Twilio Docs", "Developer docs", "https://mcp.twilio.com/docs", "Search Twilio guides and API references."),
    open("digitalocean-docs", "DigitalOcean Docs", "Developer docs", "https://docs.mcp.digitalocean.com/mcp", "Find guides for DigitalOcean services."),
    open("amplitude-docs", "Amplitude Docs", "Developer docs", "https://amplitude.com/docs/api/mcp", "Search public Amplitude guides and reference pages."),
    open("astro-docs", "Astro Docs", "Developer docs", "https://mcp.docs.astro.build/mcp", "Find guides and examples for building sites with Astro."),
    open("svelte-docs", "Svelte Docs", "Developer docs", "https://mcp.svelte.dev/mcp", "Browse Svelte documentation and read specific sections."),
    Entry {
        id: "context7",
        name: "Context7",
        about: "Find library documentation and code examples by version.",
        category: "Developer docs",
        url: "https://mcp.context7.com/mcp",
        sign_in: SignIn::Key,
        key_url: "https://context7.com/dashboard",
        own_account: true,
        sign_in_site: "",
    },
    open("deepwiki", "DeepWiki", "Research", "https://mcp.deepwiki.com/mcp", "Ask questions about any public GitHub project."),
    open("exa", "Exa", "Research", "https://mcp.exa.ai/mcp", "Search the web for research."),
    app("x-com", "X", "Social", "https://api.x.com/mcp", "Search posts, news and trends, and draft or publish with your approval."),
    app("buffer", "Buffer", "Social", "https://mcp.buffer.com/mcp", "Draft, schedule and review posts across your social channels."),
    app("meta-ads", "Meta Ads", "Social", "https://mcp.facebook.com/ads", "Inspect your Meta ad campaigns and performance."),
    Entry { sign_in_site: "google.com", ..app("gmail", "Gmail", "Work", "https://gmailmcp.googleapis.com/mcp/v1", "Search your email and prepare drafts for your approval.") },
    Entry { sign_in_site: "google.com", ..app("google-calendar", "Google Calendar", "Work", "https://calendarmcp.googleapis.com/mcp/v1", "Check your schedule and propose calendar changes.") },
    app("slack", "Slack", "Work", "https://mcp.slack.com/mcp", "Search channels and messages, and send replies you approve."),
    app("calendly", "Calendly", "Meetings", "https://mcp.calendly.com", "Check availability and manage your scheduling links."),
    app("figma", "Figma", "Design", "https://mcp.figma.com/mcp", "Read your design files, frames and components."),
    open("coingecko", "CoinGecko", "Markets", "https://mcp.api.coingecko.com/mcp", "Look up public crypto prices, market data and trends."),
    app("coinbase", "Coinbase", "Markets", "https://agents.coinbase.com/mcp", "Check your Coinbase portfolio and prepare orders for Mac approval."),
];

pub fn find(id: &str) -> Option<&'static Entry> {
    CATALOG.iter().find(|entry| entry.id == id)
}

/// The listed service a host belongs to, by its site.
pub fn at_site(host: &str) -> Option<&'static Entry> {
    let site = super::site::of(host);
    CATALOG.iter().find(|entry| entry.sites().any(|own| own == site))
}

/// The listed service whose name or id this is, or could be taken for.
pub fn named_like(name: &str) -> Option<&'static Entry> {
    let plain = |text: &str| text.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect::<String>();
    let wanted = plain(name);
    CATALOG.iter().find(|entry| plain(entry.name) == wanted || plain(entry.id) == wanted)
}

/// The entry that answers at this address's host. A plugin names its apps by address, often an older
/// one at the same host.
pub fn for_url(raw: &str) -> Option<&'static Entry> {
    let wanted = super::check_endpoint(raw).ok()?;
    if wanted.as_str() == "https://mcp.sentry.dev/sse" {
        return find("sentry");
    }
    CATALOG.iter().find(|entry| url::Url::parse(entry.url).is_ok_and(|url| url == wanted))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plugin_addresses_preserve_distinct_paths_ports_and_credentials() {
        assert_eq!(for_url("https://MCP.CONTEXT7.COM:443/mcp").unwrap().id, "context7");
        for address in [
            "https://mcp.context7.com/mcp/oauth",
            "https://mcp.context7.com:8443/mcp",
            "https://mcp.context7.com/MCP",
            "https://mcp.context7.com/mcp?scope=other",
            "https://mcp.sentry.dev/other",
        ] {
            assert!(for_url(address).is_none());
        }
    }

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
