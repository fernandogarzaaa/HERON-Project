# Agent Link Phase 3: decision log

Built on 2026-12-21, on branch `claude/project-thread-uf8721` (based on `integration/0.4.2` at 1c2bcf0),
against [the Agent Link design](agent-link.md) work units U9, U10, U10p, U11, U12 and U13. The owner asked for
autonomous work with no questions, so every call the design left open is recorded here with its reason and
how to undo it.

| # | Decision | Why | Undo / revisit |
|---|---|---|---|
| D1 | Added `GET /api/link/enrollment` (the design lists only POST and DELETE). It answers `{"enrolled": false, "owner_verdict"}` or the stored enrollment with `stale`. | Settings has to show Enrolled, Re-enroll (stale) or Not enrolled after a restart, and the switch state of "Trust my verified voice". The templates are returned to the app that made them, over the token-guarded loopback API only. | Drop the template arrays from the body if only the status line is wanted. |
| D2 | `camera_look` refuses **before** the policy step (Agent Link off, Talk or desk session, owner not present, CLI provider), and audits "refused". | An ask card for a look that can't run would be a prompt to approve nothing. Refusing first also means a spoken "look at this" in a desk session never shows a card at all. | Move the refusal after `Policy::decide` if a card is wanted even then. |
| D3 | One look broker per Heron home directory (a global registry keyed by home). | The tool runs inside an agent turn and the frame arrives on an HTTP route; both need the same pending-id map without threading it through `ToolCtx`. Tests with separate homes stay apart. | Put the broker on `App` if more state needs to live with it. |
| D4 | The frame is a `#[serde(skip)]` `images` field on `Message`, cleared after the turn. | It can't reach the database or the transcript by construction: serialisation never sees it. `frame_is_not_persisted` checks the stored rows. | None needed. |
| D5 | A provider that rejects image input gets the same call again once without frames, and the user sees "the model can't see images" once (kv note `link:vision_rejected`). | The design asks for a clean failure, not a broken turn. Retrying once keeps the answer. | Remove the retry to fail the turn instead. |
| D6 | CLI providers refuse images with "Bad request: a CLI provider does not support image input", checked first in `chat()`. | CLI tools take text on stdin; silently dropping the frame would make the model claim to have seen it. | None. |
| D7 | Owner name in the refusal text falls back to "the owner". | Not every install has a name configured. | Cosmetic. |
| D8 | Model conversion runs on GitHub's macOS runner (workflow `identity-models.yml`), which checks the conversion on a pull request that changes it. It commits the compiled models only when run by hand with "commit" ticked. | huggingface.co and download.pytorch.org are blocked from the build container, and Core ML parity and `coremlcompiler` need macOS anyway. The script also runs on the owner's Mac. | Run `packaging/macos/convert-identity-models.sh` locally and commit the output instead; then delete the workflow. |
| D9 | The voice model needed a converter for `aten::prod` (coremltools 9.0 has none). `convert.py` maps it onto MIL `reduce_prod`. The 50-input parity check (cosine ≥ 0.999) is what proves the mapping is right. | First conversion run failed on that op. | If coremltools adds the op, the shim steps aside by itself (it checks the registry). |
| D10 | LibriSpeech dev-clean is pinned at SHA-256 `76f87d09…8ab3`. | OpenSLR publishes MD5 only; this value matches torchaudio 2.8.0's own checksum table for the same URL, and the first conversion run downloaded the same bytes. | Re-pin if OpenSLR republishes. |
| D11 | `identity.sha256` hashes the **compiled** `.mlmodelc` folders, and those hashes go to the core as `face_sha256`/`voice_sha256`. The ONNX pins are folded into the enrollment version by the core. | Any change to what the app actually runs makes the enrollment stale. | None. |
| D12 | "Trust my verified voice" can't be switched on in the app until measured rates exist (`IdentityStore.measuredRates`, nil today). The core setting is unchanged. | The spike's go condition 5: the owner turns it on only after seeing the measured rates, including replay and photo. Nobody has run the measurement protocol yet. | Fill `measuredRates` from the measurement export once the protocol has been run. |
| D13 | Thresholds stay at the spike's estimates (face 0.45, voice 0.55). | Measuring needs the owner, five other people and the replay setup; it can't be done from here. | U13's "Measured rates" section says what is still to measure. |
| D14 | The Swift end-to-end voice check (Swift fbank, then Core ML) uses cosine ≥ 0.995 against the ONNX output on torchaudio's fbank; the model-only parity in `convert.py` is ≥ 0.999. | The end-to-end path adds the float32 FFT difference between Swift and torchaudio. `FbankTests` bounds that separately (largest difference < 0.05). | Tighten once the test prints the measured cosine; it passed at this bound on macOS CI. |
| D15 | A look request older than 5 s on arrival, or a frame that arrives after the 5 s expiry, posts nothing in the app (the core would answer 410 anyway). | Don't send a frame the core will refuse; the camera isn't even asked for a late id. | None. |
| D16 | Without the compiled models in the app, identity is off and Settings says so; look frames come from the identity camera, so "look at this" needs the models too. | A look needs the owner present, which needs a face score, which needs the face model. | None. |
| D17 | The look card names the endpoint's host for the default `http` provider ("OpenRouter", "OpenAI", or the host), not "http". | Found in the live run: "Send one camera frame to http?" doesn't tell the owner where the frame goes. | None. |
| D18 | Enrollment JSON shows thresholds rounded to 4 places (0.45). The version hash still uses the exact f32 bits. | Found in the live run: it showed 0.44999998807907104. | None. |
| D19 | In-memory stores (tests and evals only) read with `PRAGMA read_uncommitted`. Files on disk are unchanged. | macOS CI failed once on `stopped_run_rehashes_without_a_notice` with "database table is locked: audit". The same failure is on an older branch (07dc935), so it predates this work. SQLite's shared cache answers a reader at once while a table is being written, and `busy_timeout` doesn't cover that. `an_in_memory_read_during_a_write_is_not_refused` reproduces the exact error without the fix. | Drop the pragma if in-memory stores stop using a shared cache. |
| D20 | The core itself refuses a stale enrollment (`Enrollment::stale`), for verdicts and for presence. | Found while closing the mutation gaps. `GET /api/link/enrollment` shows a stale record's recomputed version, and evidence naming that version would have passed. Only the app's own check stood in the way; the design says every verdict is `enrollment_stale` until re-enrollment. `enrollment_stale_after_model_change` now covers it. | None. |

## What was checked, and how

*   Mutation checks (pstack "prove it works"): removing the `camera_look` once-only line made
    `camera_look_asks_in_every_mode` fail; disabling the pre-policy refusal made
    `camera_look_refused_in_desk_session` and `cli_provider_refuses_images` fail. Both were restored.
*   `cargo mutants` on `enrollment.rs` and `look.rs`: 96 deliberate breakages, 5 of which didn't compile. The tests caught
    65 of the other 91. With the tests added since, they catch 90. The last one is a second check that sealing changed the
    text, which can't fail on its own. This run is scoped to the two new files and a filtered set of lib tests; the design's
    full `testteeth run --base main` over the whole 0.4.2 diff was not run.
*   The live run against `heron serve` is in [agent-link-phase3-proof.md](agent-link-phase3-proof.md).
*   The Swift code can't build in the Linux container, so macOS CI builds and tests it. All 18 new Swift tests pass
    there, including the shipped Core ML models against the ONNX reference and the Swift fbank against torchaudio
    (largest difference under 0.05).

## Not done, and why

*   **Measured rates.** The measurement protocol needs the owner's Mac and other people. Settings keeps
    "Trust my verified voice" off until it has been run.
*   **Real camera and microphone.** The Mac app's identity pipeline is exercised by unit tests with fake
    camera, scorer and core; the Core ML models are checked against the Python reference on macOS CI.
    Nobody has enrolled a real face yet.
