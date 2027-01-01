# HERON performance and correctness audit

This audit starts at `570afc0f3a007da96e437d1e75ef8af09199ae4c`. It covers memory retrieval and trust, scheduled-job admission, event replay, and the boundaries between the Rust core and its clients. It is a targeted source audit with regression tests, not a full security certification or release qualification.

The inspected implementation is in [memory retrieval](../../src/memory.rs), [persistence](../../src/store.rs), [job execution](../../src/app.rs), [event replay](../../src/events.rs), and the [Swift event stream](../../macos/HeronMac/Sources/HeronCore/EventStream.swift).

## Findings

| Priority | Finding | Trigger and consequence | Disposition |
|---|---|---|---|
| High | Outside-memory confirmation protection has a candidate cutoff | More than 3,000 higher-priority memories hide an unconfirmed external fact whose embedding is stale. An agent echo can become a new confirmed fact. | Fix the complete unconfirmed fallback scan in `Memory::save_detailed`; exercise both confirmed and unconfirmed filler rows. |
| High | Pause is checked before the due-job batch, not between jobs | Pause while job A awaits its model. Previously queued job B starts afterward, despite the kill-switch promise. | Check pause before each schedule is advanced or claimed; preserve B for resume. |
| Medium | Typo search applies standing after the candidate cutoff | 3,000 opposite-standing rows crowd a relevant memory out of a confirmed-only or unconfirmed-only search. | Apply standing in SQL before limiting candidates. |
| Medium | Resume cursors are not unique across core restarts | Old cursor 5, restarted bus already at 10. `EventBus::subscribe` replays 6–10 without resync, losing new-process events 1–5. | Fixed later: each process numbers from the clock (`EventBus::for_process`), so an old cursor always resyncs. No protocol change was needed. |
| Medium | One slow scheduled job delays all later jobs and maintenance | `run_due_schedules` awaits jobs sequentially; `scheduler_tick` awaits that whole batch before notices and health checks. | Fixed later: `src/job_pool.rs` runs up to three due jobs at once, outside the tick. |
| Performance | Cached vectors are copied on every warm access | `Store::cached_embeddings` clones every vector while holding the cache mutex. Work grows with corpus size even on a hit. | Immutable shared snapshots; benchmark both retrieval and complete memory search. |

The search candidate limit remains 3,000 **eligible** rows for the spelling channel. This PR fixes cross-standing starvation, not exhaustive typo search over unlimited memories. The security fallback has no such candidate cutoff. Its cost still grows with the unconfirmed corpus; completeness takes priority over silently trusting an unchecked fact.

## What would make HERON much faster

There is no evidence that the whole product can become 100 times faster. A local helper can improve that much while model generation still dominates the user wait. Measure time to first token, complete turn latency, scheduler delay, cold launch, memory search, and peak resident memory separately.

1. Remove repeated vector copies first. Cache immutable decoded snapshots, retain generation and dimensionality invalidation, and borrow vectors during scoring. No new vector database or dependency is needed.
2. Measure model round trips. Reuse the existing `run_program` code mode and deterministic workflows for approved multi-step tasks. One model-planned program can replace repeated tool-result round trips, but every call must retain the existing permission gate. Benchmark identical tasks, outcomes, approvals, token use, and failures.
3. Make scheduling responsive. Dispatch claimed jobs through a bounded queue, with per-job cancellation and time budgets. Keep local reminders and maintenance independent of slow model and shell work. Preserve atomic claims, pause at admission, restart recovery, and run records. Test with one blocked job and another reminder that must progress.
4. Reduce memory ranking work only after measuring large corpora. Replace complete sorting with deterministic top-k selection where only 40 candidates are consumed. Consider a local vector index only when exact scanning becomes material. Compare recall, trust filtering, correction history, and account isolation against exact search.
5. Move blocking work away from asynchronous request handlers where profiles justify it. SQLite access currently uses a shared synchronous connection mutex. Introduce an explicit database executor before adding connection pools; retain serialized transactions and audit ordering. Measure lock wait, query time, and UI latency first.

6. Shorten the development loop. The main CI workflow rebuilds Rust without a dependency-cache step. Add toolchain/lockfile/OS-keyed caching and measure cold versus warm jobs. Keep final release checks, but run focused changed-behavior tests first. Mutation execution must still cover its declared scope and threshold.

## Refactor in independently testable stages

| Boundary | Proposed change | Acceptance evidence |
|---|---|---|
| Memory and store | Share immutable vectors; centralize standing-filtered row selection | Same ranked IDs, complete outside-fact protection, cache invalidation after edits, deletion, confirmation, and changed vector dimensions |
| Scheduler in `src/app.rs` | Extract admission and dispatch from job execution | Atomic claims, no new starts after pause is observed, bounded concurrency, cancellation, crash recovery, prompt local reminders |
| Events and clients | Use a cursor containing process generation and sequence | Restart with overlapping sequences forces resync; reconnect within a process neither loses nor duplicates events; Rust, Swift, and web clients agree |
| HTTP in `src/server.rs` | Move routes by domain with shared request/response types | Existing authentication, local-only writes, taint, and error behavior remain identical; contract tests cover all clients |
| Persistence in `src/store.rs` | Group queries by domain behind the existing Store facade | Migration, backup, encryption, append-only audit, and rollback tests remain green; no generic repository framework |

Do not begin with a wholesale rewrite of `app.rs` or `server.rs`. Extract one behavior and its tests at a time. Their size is a maintenance signal, not proof of a performance bottleneck.

## Capabilities to add next

- **Performance diagnostics.** An opt-in local view of time spent in model calls, tools, database waits, and queue waits. Keep metadata only, not prompts or credentials. Export a redacted diagnostic bundle.
- **Large-memory maintenance.** Show pending reindex count, active embedder and dimensions, unconfirmed backlog, and reindex progress. Allow pause/resume of indexing without weakening trust rules.
- **Job controls.** Show queue position, deadline, next attempt, and cancellation status. Add per-job timeout and retry policies with durable idempotency for effects; never blindly retry a write.
- **Restart-safe activity.** Make the event-generation cursor change before expanding streaming to more clients.
- **Search explanations.** Build on the existing `matched` rankings to show whether a result came from words, meaning, or spelling and whether its source needs confirmation.

Messaging channels, personas, and API-key models already have open PRs at audit time (#239–241, #237, and #236). Review and integrate those branches separately rather than implement competing versions here.

## Verification

The [verification report](2026-12-16-verification.md) records executed commands, regression results, measurements, and gaps. The release gate includes desktop, native credential stores, live provider containment, and the owner's trial. A focused Rust pass does not establish those gates.
