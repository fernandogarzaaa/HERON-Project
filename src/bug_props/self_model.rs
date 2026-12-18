//! Property test for audit C27: the self-report states only the span its rows cover.

use super::*;
use crate::prop_gen::Rng;

#[test]
fn prop_a_report_claims_the_whole_span_only_when_its_rows_cover_it() {
    for seed in 0..3000u64 {
        let mut r = Rng::new(seed);
        let now = 1_900_000_000 + r.below(1_000_000) as i64;
        let span = *r.pick(&[WEEK, DAY]);
        let words = if span == WEEK { "last 7 days" } else { "last 24 hours" };
        let read = r.below(RECORDS + 3);
        let oldest = r.chance(8).then_some(()).map_or(Some(now - r.below(2 * span as usize) as i64), |_| None);
        let w = Window::of(oldest, read, now, span, words);
        let full = read >= RECORDS && oldest.is_some_and(|ts| ts > now - span);
        if full {
            assert!(!w.text.contains(words) && w.text.contains(&format!("newest {RECORDS}")), "seed {seed}: a full read claimed the whole span: {}", w.text);
        } else {
            assert_eq!(w.text, format!("in the {words}"), "seed {seed}: a read that covers the span changed its wording");
        }
    }
}
