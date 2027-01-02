//! What a coin's price did, worked out from daily prices. It describes the past and forecasts nothing.

use super::net::{dec, whole, Net, Req};
use super::{coin, exchange, show, Dec, Platform};
use anyhow::{anyhow, Result};
use rust_decimal::prelude::ToPrimitive;
use serde_json::Value;

/// One day: when it began, its highest, lowest and last price, and how much was traded, in the coin.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Day {
    pub at: i64,
    pub high: f64,
    pub low: f64,
    pub close: f64,
    pub volume: f64,
}

/// Daily prices from one place, the oldest first.
#[derive(Debug, Clone, PartialEq)]
pub struct Series {
    pub from: &'static str,
    pub quote: String,
    pub days: Vec<Day>,
}

fn day(row: &Value, at: i64, volume: usize) -> Option<Day> {
    let n = |i: usize| dec(&row[i]).ok()?.to_f64().filter(|n| *n > 0.0);
    Some(Day { at, high: n(2)?, low: n(3)?, close: n(4)?, volume: dec(&row[volume]).ok()?.to_f64()? })
}

/// About three months of days, from Coins.ph, or from Kraken when that has too few.
pub async fn series(net: &Net, coin: &str) -> Result<Series> {
    let mut best: Option<Series> = None;
    for quote in ["USDT", "PHP"] {
        let Ok(v) = net.send(Req::get(format!("https://api.coins.xyz/openapi/quote/v1/klines?symbol={coin}{quote}&interval=1d&limit=91"))).await else { continue };
        let days: Vec<Day> = v.as_array().into_iter().flatten().filter_map(|r| day(r, whole(&r[0]) / 1000, 5)).collect();
        if days.len() > best.as_ref().map_or(0, |b| b.days.len()) {
            best = Some(Series { from: "Coins.ph", quote: quote.into(), days });
        }
    }
    if best.as_ref().is_none_or(|b| b.days.len() < 31) {
        let name = match coin { "BTC" => "XBT", "DOGE" => "XDG", other => other };
        if let Ok(v) = net.send(Req::get(format!("https://api.kraken.com/0/public/OHLC?pair={name}USD&interval=1440"))).await {
            let rows = v["result"].as_object().into_iter().flatten().find(|(k, _)| *k != "last").and_then(|(_, r)| r.as_array()).cloned().unwrap_or_default();
            let days: Vec<Day> = rows.iter().skip(rows.len().saturating_sub(91)).filter_map(|r| day(r, whole(&r[0]), 6)).collect();
            if days.len() > best.as_ref().map_or(0, |b| b.days.len()) {
                best = Some(Series { from: "Kraken", quote: "USD".into(), days });
            }
        }
    }
    let mut found = best.filter(|b| b.days.len() >= 2).ok_or_else(|| anyhow!("Heron found no daily prices for {coin} at Coins.ph or Kraken."))?;
    found.days.sort_by_key(|d| d.at);
    Ok(found)
}

#[derive(Debug, Clone, PartialEq)]
pub struct Figures {
    /// Change in percent over so many days, where there are enough.
    pub changes: Vec<(usize, f64)>,
    pub high: f64,
    pub low: f64,
    /// The deepest fall from a high point, in percent.
    pub fall: f64,
    /// How much a usual day moved over the last 30, in percent.
    pub swing: Option<f64>,
    pub average: Vec<(usize, f64)>,
    /// Trading in the last seven full days against the average before, in percent.
    pub volume: Option<f64>,
}

pub fn figures(days: &[Day]) -> Figures {
    let close: Vec<f64> = days.iter().map(|d| d.close).collect();
    let last = close.last().copied().unwrap_or(0.0);
    let mean = |v: &[f64]| v.iter().sum::<f64>() / v.len().max(1) as f64;
    let ago = |n: usize| close.len().checked_sub(n + 1).map(|i| close[i]);
    let (mut top, mut fall) = (0.0f64, 0.0f64);
    for c in &close {
        top = top.max(*c);
        fall = fall.min((c / top - 1.0) * 100.0);
    }
    let moves: Vec<f64> = close.windows(2).map(|w| (w[1] / w[0]).ln()).collect();
    let swing = (moves.len() >= 30).then(|| {
        let some = &moves[moves.len() - 30..];
        let m = mean(some);
        (some.iter().map(|x| (x - m).powi(2)).sum::<f64>() / 29.0).sqrt() * 100.0
    });
    // The last row is today and not over yet.
    let traded: Vec<f64> = days.iter().rev().skip(1).map(|d| d.volume).collect();
    let volume = (traded.len() >= 30).then(|| (mean(&traded[..7]), mean(&traded[7..]))).filter(|(_, b)| *b > 0.0).map(|(a, b)| (a / b - 1.0) * 100.0);
    Figures {
        changes: [1, 7, 30, 90].into_iter().filter_map(|n| Some((n, (last / ago(n)? - 1.0) * 100.0))).collect(),
        high: days.iter().map(|d| d.high).fold(0.0, f64::max),
        low: days.iter().map(|d| d.low).fold(f64::INFINITY, f64::min),
        fall,
        swing,
        average: [7, 30].into_iter().filter(|n| close.len() >= *n).map(|n| (n, mean(&close[close.len() - n..]))).collect(),
        volume,
    }
}

fn round(n: f64) -> String {
    Dec::from_f64_retain(n).map(|d| show(d.round_sf(6).unwrap_or(d))).unwrap_or_default()
}

/// The figures in words, each with where it is from.
pub async fn report(net: &Net, raw: &str) -> Result<String> {
    let coin = coin(raw).ok_or_else(|| anyhow!("Which coin? Use its short name, such as BTC."))?;
    let s = series(net, &coin).await?;
    let f = figures(&s.days);
    let last = s.days.last().map(|d| d.close).unwrap_or(0.0);
    let (n, q) = (s.days.len(), &s.quote);
    let mut out = vec![format!("{coin} at {}: {} {q}, read {}.", s.from, round(last), chrono::Utc::now().format("%Y-%m-%d %H:%M UTC"))];
    out.push(format!("Change: {}.", f.changes.iter().map(|(d, c)| format!("{c:+.1}% in {d} day{}", if *d == 1 { "" } else { "s" })).collect::<Vec<_>>().join(", ")));
    out.push(format!("Over {n} days: highest {} {q}, lowest {} {q}, deepest fall from a high {:.1}%.", round(f.high), round(f.low), f.fall));
    if let Some(swing) = f.swing {
        out.push(format!("A usual day in the last 30 moved about {swing:.1}% either way."));
    }
    if !f.average.is_empty() {
        out.push(format!("Average price: {}.", f.average.iter().map(|(d, a)| format!("{} {q} over {d} days", round(*a))).collect::<Vec<_>>().join(", ")));
    }
    if let Some(v) = f.volume {
        out.push(format!("Trading at {} in the last 7 full days was {v:+.0}% against the weeks before.", s.from));
    }
    // A second place, so that one wrong or thin market does not pass for the price.
    let (other, name) = if s.from == "Kraken" { (Platform::Coins, "Coins.ph") } else { (Platform::Kraken, "Kraken") };
    let in_dollars = match q.as_str() {
        "PHP" => exchange::prices(net, Platform::Coins).await.ok().and_then(|p| exchange::worth("PHP", &p)).and_then(|p| p.to_f64()).map(|p| p * last),
        _ => Some(last),
    };
    let second = exchange::prices(net, other).await.ok().and_then(|p| exchange::worth(&coin, &p)).and_then(|p| p.to_f64());
    out.push(match in_dollars.zip(second) {
        Some((a, b)) if (a / b - 1.0).abs() > 0.02 => format!("Careful: {name} has it at ${}, {:.1}% apart. One of the two may be thin or late.", round(b), (a / b - 1.0).abs() * 100.0),
        Some((_, b)) => format!("{name} agrees: ${}.", round(b)),
        None => format!("It could not be checked against {name}."),
    });
    out.push("These figures describe the past. They don't say what the price will do. Tell the user that, name the sources, keep what is known apart from opinion, and never present a trade as safe or a sure profit. For news, search the web and name each source.".into());
    Ok(out.join("\n"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn figures_from_known_days() {
        // 91 days that rise by one each, but for a fall by half on the last.
        let mut days: Vec<Day> = (0..91).map(|i| Day { at: i, high: 101.0 + i as f64, low: 99.0 + i as f64, close: 100.0 + i as f64, volume: if i >= 83 { 20.0 } else { 10.0 } }).collect();
        days[90].close = 94.5;
        let f = figures(&days);
        assert_eq!(f.changes.iter().map(|c| c.0).collect::<Vec<_>>(), [1, 7, 30, 90]);
        assert!((f.changes[0].1 + 50.0).abs() < 1e-9 && (f.changes[3].1 + 5.5).abs() < 1e-9, "{f:?}");
        assert!((f.fall + 50.0).abs() < 1e-9 && f.high == 191.0 && f.low == 99.0);
        assert!(f.volume.unwrap() > 90.0 && f.swing.unwrap() > 5.0);
        let short = figures(&days[..3]);
        assert!(short.swing.is_none() && short.volume.is_none() && short.changes.len() == 1, "nothing is made up from too few days");
    }
}
