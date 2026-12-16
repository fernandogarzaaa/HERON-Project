# Audit verification

Baseline source is `570afc0f3a007da96e437d1e75ef8af09199ae4c`. All new scenarios use temporary or in-memory stores and mock model responses. They do not use an owner's HERON database or a live model account.

## Regressions

| Scenario | Baseline with new test | Fixed behavior |
|---|---|---|
| Unconfirmed outside fact beyond 3,000 candidates | Creates ID 3002 as settled instead of retaining unconfirmed ID 3001 | Retains the unconfirmed fact, with both confirmed and unconfirmed filler populations |
| Typo search with 3,000 opposite-standing candidates | Returns no result instead of ID 3001 | Returns the eligible fact in both standing directions |
| Pause while first due job is blocked | Runs two jobs instead of one | Runs one; leaves the other due and unclaimed; resume runs it once |

Commands for the new scenarios:

```sh
cargo test --locked --lib candidate_window
cargo test --locked --lib app::tests::pausing_during_a_job_leaves_the_next_job_due_until_resumed -- --exact
```

The memory fixes passed all 34 existing and new memory tests before the shared-snapshot change. After that change, the focused memory, store, and pause run passed 53 tests with one ignored manual benchmark:

```sh
env -u HERON_API_KEY -u OPENROUTER_API_KEY -u OPENAI_API_KEY \
  cargo test --locked --lib -- memory::tests store::tests \
  app::tests::pausing_during_a_job_leaves_the_next_job_due_until_resumed
```

The first full-library run inherited `OPENROUTER_API_KEY`, which invalidated tests asserting that no key exists. Credentials were removed only from subsequent test subprocess environments. No owner settings or credentials were changed. A direct test-binary run also lacked `CARGO_MANIFEST_DIR`, which one mail-draft test requires to test environment stripping. The final invocation restores that Cargo-provided variable without changing the test.

The evaluation-runner tests passed 202 tests:

```sh
cd eval
python3 -m unittest tests.test_adapter tests.test_check_gate tests.test_check_tasks \
  tests.test_g7 tests.test_genesis_verifier tests.test_pass_rules tests.test_runner tests.test_scripts
```

## Final normal-test results

- Library suite: **1,215 passed, 0 failed, 5 ignored**, 146.08 seconds. The ignored cases include live CLI/credential checks and the manual benchmark. The benchmark was run separately.
- HTTP integration suite: **27 passed**, 71.52 seconds.
- Security-invariant suite: **14 passed**, 22.35 seconds.
- Evaluation-runner suite: **202 passed**.
- `cargo clippy --locked --all-targets -- -D warnings`: **passed**.
- `git diff --check`: **passed**.

The final library run used the just-built test executable with Cargo's required manifest variable restored:

```sh
env -u HERON_API_KEY -u OPENROUTER_API_KEY -u OPENAI_API_KEY \
  CARGO_MANIFEST_DIR="$PWD" target/debug/deps/heron-6fbad46fea135c78
```

The HTTP and policy scenarios ran through Cargo:

```sh
env -u HERON_API_KEY -u OPENROUTER_API_KEY -u OPENAI_API_KEY \
  cargo test --locked --test security_invariants --test integration
```

These are default-feature local tests. Optional real-browser and live-provider qualification flags were not enabled. The applicable memory, trust, retrieval, and pause/resume simulation scenarios passed; this is not a full release simulation verdict.

## Performance method

Build the baseline and candidate with `cargo test --locked --release --lib --no-run`. Keep copies of the emitted test executables, then run:

```sh
python3 scripts/bench-memory-cache.py /path/to/baseline-test /path/to/candidate-test \
  --out memory-cache.json
```

The script runs five alternating baseline/candidate pairs. Each invocation uses the existing benchmark's 2,000-memory fixture and five samples per operation. The summary is the median of the five invocation medians; ranges cover those invocation medians. Times exclude process startup and fixture construction. Each invocation checks vector equality and ranked-ID equality between its own cold/warm reads, plus nonempty results. It does not compare IDs across the two binaries. Behavioral regression tests supply separate correctness evidence.

Warm snapshot access excludes similarity scoring, sorting, and database result lookup. Complete `Memory::search` includes those operations and updates access metadata, but excludes model calls and the HTTP/native UI. There is no whole-app speedup claim. Concurrent builds were active on this machine during preparation; timings must retain their ranges and this limitation.

## Measured result

Warm vector-snapshot access was faster in this fixture. The observed median ratio was **220 times**, with non-overlapping invocation-median ranges. Complete memory-search performance is **inconclusive** under the concurrent load. No cold-search, hash-cache, or application-wide speedup is established.

| Operation | Baseline median | Candidate median | Baseline range | Candidate range |
|---|---:|---:|---:|---:|
| Warm vector snapshot | 91.750 µs | 0.417 µs | 86.000–1450.708 µs | 0.209–0.500 µs |
| Complete warm memory search | 4.924 ms | 4.696 ms | 2.102–31.155 ms | 2.218–11.077 ms |
| Cold vector snapshot | 0.653 ms | 1.008 ms | 0.620–4.959 ms | 0.573–2.130 ms |

[Raw samples, full metrics, and source blob identities](evidence/memory-cache.json) include all five alternating pairs, successful test output, and the unchanged hash-cache controls. Those controls also vary considerably, which is why the complete-search difference is not treated as a gain.

The removed work is a deep copy of 2,001 vectors of 384 floats in the warm-vector fixture, about 3.07 MB plus row allocations per access. The candidate retains an immutable `Arc` snapshot. This mechanism is established by the source change; a separate macOS sampling attempt saw allocator activity but the stripped release executable did not provide function-level attribution. Snapshot access is no longer proportional to the corpus payload. Similarity scoring, sorting, and row lookup remain in complete search. The 220-times result applies only to the cached-snapshot operation, not to chat, model generation, or the entire search path.

## Mutation gate

**Not verified.** TestTeeth used the repository's 70% threshold from `scripts/verify-v1.sh`, with a ten-minute execution budget. It was stopped at 590.27 seconds inside that budget. The baseline passed; its build consumed 410.70 seconds. Only 5 of 14 generated mutations finished: 3 caught, 1 survived, and 1 did not compile. Nine have no completed result. There is no complete score and no mutation-gate pass.

The survivor changes the generation equality check in `Memory::vectors`, preventing a newly decoded snapshot from being cached. Value-based tests still return the correct memories, so they do not catch the performance regression. A deterministic cache-reuse or allocation regression check remains follow-up work. The timing benchmark measures reuse but is not an enforced performance test in the normal suite.

[Preserved partial outcomes and the full mutation list](evidence/mutation-incomplete.json) make the coverage gap explicit. The invocation selected changed Rust code and focused library tests:

```sh
python -m testteeth run src/memory.rs src/store.rs src/app.rs \
  --root . --base 570afc0f3a007da96e437d1e75ef8af09199ae4c \
  --lang rust --workers 1 --fail-under 70 --json testteeth.json \
  --engine-args '--copy-target=true -- --lib -- memory::tests store::tests app::tests::pausing_during_a_job_leaves_the_next_job_due_until_resumed'
```

No complete TestTeeth JSON report was produced before interruption; the linked file is explicitly a partial engine-outcome summary, not a replacement grade. The benchmark Python utility was exercised by the measurement run, not mutation-graded.

## Review and release boundaries

An independent same-model source review checked the final Rust diff, tests, and audit findings. It caught an accidental by-value integer dereference during the snapshot edit; that compile error was corrected before final verification. The comment review found no actionable added comments. Cross-vendor review was unavailable.

The applicable local simulation scenarios are memory trust preservation, standing-filtered retrieval, snapshot invalidation, and queued-job pause/resume. These are narrower than the full HERON release qualification. Desktop and Swift builds, native credential-store qualification, live model containment, neural downloads, and the owner's trial are not established by this audit.

The pstack choices were concrete: Prove It Works required failing-before/passing-after regressions; Test Behavior Not Implementation kept assertions on returned memories and job state; Foundational Thinking selected immutable snapshots; Laziness Protocol avoided a broad rewrite; Explain the Number kept the cache-access result separate from complete-search latency.
