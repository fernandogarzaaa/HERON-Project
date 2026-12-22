//! Property test for audit C24: a call made inside `run_program` counts as a use of its grant.

use super::*;
use crate::prop_gen::Rng;

#[test]
fn prop_a_programs_step_marker_is_removed_and_nothing_else_is() {
    let inner = ["", "{\"path\":\"a.txt\"}", "[x] y", "] ", "[run_program", "step 3] ", "{\"q\":\"[run_program x step 1] \"}", "plain", " leading", "é日本"];
    for seed in 0..2000u64 {
        let mut r = Rng::new(seed);
        let tail = format!("{}{}", r.pick(&inner), r.pick(&inner));
        let id = *r.pick(&["abc", "p-1", "0f3a", "x_y"]);
        let wrapped = format!("[{} {id} step {}] {tail}", crate::code_mode::RUN_PROGRAM, r.below(50));
        assert_eq!(without_step(&wrapped), tail, "seed {seed}: {wrapped:?}");
        if !tail.starts_with('[') || !tail.starts_with(&format!("[{}", crate::code_mode::RUN_PROGRAM)) {
            assert_eq!(without_step(&tail), tail, "seed {seed}: arguments with no marker changed: {tail:?}");
        }
    }
}
