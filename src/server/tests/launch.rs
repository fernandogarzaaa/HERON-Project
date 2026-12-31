use crate::{app::App, config::Config, server::start_native_endpoint};
use std::{env, io::Write, path::PathBuf, sync::Arc, time::{Duration, Instant}};

#[test]
fn native_startup() -> anyhow::Result<()> {
    let Ok(mode) = env::var("HERON_MEASURE_CORE") else {
        return Ok(());
    };
    anyhow::ensure!(env::var("HERON_TEST_ISOLATION").as_deref() == Ok("1"));
    let root = env::temp_dir().canonicalize()?;
    let home = PathBuf::from(env::var("HERON_HOME")?).canonicalize()?;
    anyhow::ensure!(home == root.join("data") && root.file_name().is_some_and(|n| n.to_string_lossy().starts_with("core-bench-")));
    anyhow::ensure!(matches!(mode.as_str(), "first" | "restart" | "paused"));
    if mode != "restart" {
        anyhow::ensure!(std::fs::read_dir(&home)?.next().is_none());
    } else {
        anyhow::ensure!(home.join("started").is_file());
    }

    let clock = Instant::now();
    tokio::runtime::Runtime::new()?.block_on(async {
        let cfg = Config::load()?;
        anyhow::ensure!(cfg.home == home);
        crate::crash_reports::start(&home);
        let _starting = crate::evolution::health::note_start_on_boot(&cfg);
        let workspace = cfg.app_workspace();
        anyhow::ensure!(workspace == root.join("Heron"));
        let config = clock.elapsed();
        let app = Arc::new(App::build(cfg, workspace).await?);
        app.share();
        let built = clock.elapsed();
        let started = start_native_endpoint(app.clone()).await?;
        let bound = clock.elapsed();
        anyhow::ensure!(started.background_owner);
        let client = reqwest::Client::builder().no_proxy().tls_built_in_root_certs(false)
            .timeout(Duration::from_secs(15)).build()?;
        let state = || client.get(format!("http://127.0.0.1:{}/api/state", started.port))
            .header("x-heron-token", &started.token).send();
        let data: serde_json::Value = state().await?.error_for_status()?.json().await?;
        anyhow::ensure!(data["version"] == env!("CARGO_PKG_VERSION") && data["paused"] == false);
        let ready = clock.elapsed();
        println!("CORE_READY {} {} {} {}", config.as_micros(), (built - config).as_micros(),
                 (bound - built).as_micros(), (ready - bound).as_micros());
        std::io::stdout().flush()?;
        anyhow::ensure!(app.store.schema_version()? == crate::store::SCHEMA_VERSION);
        if mode == "paused" {
            app.set_paused(true);
            anyhow::ensure!(app.paused());
        }
        if mode == "first" {
            std::fs::write(home.join("started"), [])?;
        }
        println!("CORE_IDLE");
        std::io::stdout().flush()?;
        let mut input = String::new();
        std::io::stdin().read_line(&mut input)?;
        anyhow::ensure!(input.trim() == "stop");
        let after: serde_json::Value = state().await?.error_for_status()?.json().await?;
        anyhow::ensure!(after["paused"] == (mode == "paused"));
        started.task.abort();
        Ok(())
    })
}
