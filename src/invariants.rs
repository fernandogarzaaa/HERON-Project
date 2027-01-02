//! Implicit invariants of the core, settled by exhaustive enumeration over finite domains or by
//! seeded property loops. Each test names its INV id; the inventory, with what each domain holds
//! fixed, is orchestrate/heron-fixall/invariants.md. Every counterexample once recorded with
//! `#[ignore = "counterexample: ..."]` is fixed and active: none of those ignores remain, and the
//! tests pass.

mod permissions;
mod computer;
mod text;
mod config;
mod vm;
mod staged_trust;

/// A small deterministic generator (SplitMix64), so property loops are reproducible without a
/// new dependency.
pub(crate) struct Rng(u64);

impl Rng {
    pub(crate) fn new(seed: u64) -> Self {
        Rng(seed)
    }

    pub(crate) fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    pub(crate) fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }

    pub(crate) fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.below(items.len())]
    }
}
