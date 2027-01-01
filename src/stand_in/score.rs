//! How good the guesses are. Most owners say yes to most things, so being right often proves nothing:
//! the score is held against always guessing "yes".

use serde::Serialize;

/// Fewer answers than this say nothing yet.
const ENOUGH: usize = 20;
const ENOUGH_NO: usize = 5;
/// The newest guesses of one kind that are shown.
const LAST: usize = 20;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    /// Too few answers, or too few of them "no".
    Early,
    /// Always guessing "yes" does as well, or better.
    NoBetter,
    /// Ahead of it, but that could be luck.
    Ahead,
    /// Ahead by more than luck explains (one-sided sign test, p < 0.05).
    Better,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Score {
    pub total: usize,
    pub right: usize,
    /// The owner said yes.
    pub yes: usize,
    pub yes_right: usize,
    /// The owner said no.
    pub no: usize,
    pub no_right: usize,
    pub verdict: Verdict,
}

/// `pairs` are (guessed yes, answered yes).
pub fn score(pairs: &[(bool, bool)]) -> Score {
    let count = |want: fn(&(bool, bool)) -> bool| pairs.iter().filter(|p| want(p)).count();
    let (yes, yes_right, no_right) = (count(|p| p.1), count(|p| p.0 && p.1), count(|p| !p.0 && !p.1));
    let (total, no) = (pairs.len(), pairs.len() - yes);
    // Against "always yes": a caught no is one it would have missed, a wrong no one it would have had.
    let (won, lost) = (no_right, yes - yes_right);
    let verdict = if total < ENOUGH || no < ENOUGH_NO {
        Verdict::Early
    } else if won <= lost {
        Verdict::NoBetter
    } else if luck(won, won + lost) < 0.05 {
        Verdict::Better
    } else {
        Verdict::Ahead
    };
    Score { total, right: yes_right + no_right, yes, yes_right, no, no_right, verdict }
}

/// The chance of at least `won` heads in `n` tosses of a fair coin.
fn luck(won: usize, n: usize) -> f64 {
    // Each step is C(n, k) / 2^n, taken from the one before in logarithms, so that no number overflows.
    let mut log = -(n as f64) * std::f64::consts::LN_2;
    let mut sum = 0.0;
    for k in 0..=n {
        if k >= won {
            sum += log.exp();
        }
        log += ((n - k) as f64).ln() - ((k + 1) as f64).ln();
    }
    sum
}

/// One kind of task.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Row {
    pub kind: &'static str,
    /// The newest guesses that count here, and how many were right.
    pub last: usize,
    pub right: usize,
    /// The "no" answers among them, and how many were caught.
    pub no: usize,
    pub no_right: usize,
}

/// A row for each kind, the most guessed first. `guesses` are newest first: (kind, guessed yes, answered yes).
pub fn by_kind(guesses: &[(&'static str, bool, bool)]) -> Vec<Row> {
    let mut rows: Vec<Row> = vec![];
    for (kind, guessed, said) in guesses {
        let at = rows.iter().position(|r| r.kind == *kind).unwrap_or_else(|| {
            rows.push(Row { kind, last: 0, right: 0, no: 0, no_right: 0 });
            rows.len() - 1
        });
        let row = &mut rows[at];
        if row.last < LAST {
            row.last += 1;
            row.right += usize::from(guessed == said);
            row.no += usize::from(!said);
            row.no_right += usize::from(!said && !guessed);
        }
    }
    rows.sort_by_key(|r| std::cmp::Reverse(r.last));
    rows
}
