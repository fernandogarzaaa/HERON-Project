# Intelligence API contract (version 1)

All routes below are authenticated under `/api`. Responses are JSON. IDs for projects,
context entries and tasks are integers; execution IDs are UUID strings. Times are Unix
seconds. Missing objects return 404, invalid lifecycle transitions 409, invalid input 400.
Collections return objects with a plural array key. GET execution is authoritative after
reconnect. Clients must display server errors and must not infer success from HTTP 202.

## Projects and memory

- GET/POST `/projects`: `{projects:[Project]}` / `{name,summary}` -> Project.
- GET/POST `/projects/{id}`: Project / `{name,summary,archived}` -> Project.
- GET/POST `/projects/{id}/context`: `{entries:[ContextEntry]}` /
  `{kind,content,source_ref:null,provenance:"owner"}` -> ContextEntry.
- DELETE `/projects/{id}/context/{entry}` -> `{ok:true}`.
- GET `/sessions/{id}/project` -> `{project_id:integer|null}`; missing session returns 404.
  Create an empty conversation with existing POST `/sessions` -> `{id}`, bind it, then send.
- POST `/sessions/{id}/project`: `{project_id:integer|null}` -> `{project_id:...}`.
  Binding is permitted only before the first message; changing a populated conversation
  returns 409. With `move:true` a conversation that has begun moves too: 409 while it is
  working, 400 for one of a channel, an automation or a team.
- GET `/projects/overview` -> `{projects:[{project,found,chats,results,agents,last_result_at,
  changed_at,state,state_chat}],finding}`. `state` is `waiting`, `stopped`, `working`,
  `finished` or null. `finding` is `{allowed,on,ai,asks:[{id,kind,one,tool,project}],loose,
  problem}`; an ask's `kind` is `join` or `put`.
- GET `/projects/{id}/overview` -> `{project,waiting,chats,results,files,notes,found,together}`.
- POST `/projects/{id}/together` -> `{session_id,message}`: the conversation that keeps the
  project's one page, and the message the app sends there. 409 while it is working.
- POST `/projects/find` `{on?,ai?}`: whether projects are made from other AI tools' sessions,
  and whether a model may name and match them. A field left out stays as it is.
- POST `/projects/find/judge` -> `{looked}`: asks the model once. It can take 90 seconds.
- POST `/projects/find/asks/{id}` `{yes}` answers one ask.
- POST `/projects/{id}/separate` `{place}` -> `{project_id}`: makes the folder at that index of
  `found.places` a project of its own.
- GET `/memories/{id}/explanation` -> `{memory,history,basis,evidence_refs:[],evidence_status}`.
  `basis` is `owner_confirmed`, `inference` or `outside`; a source label is not a URL.
  Legacy rows with no actual reference return `evidence_status:"unavailable"`.
  Existing revise/confirm routes remain canonical and revision never silently confirms.

Project fields: `id,name,summary,archived,revision,created_at,updated_at`.
ContextEntry fields: `id,project_id,kind,content,source_ref,provenance,created_at`.
Kinds: `decision,constraint,reference,open_question`. Provenance: `owner,external,inference`.
Project names are 1–120 chars, summaries at most 4000, context text at most 8000;
rendered project context is capped at 16000 chars. Archived projects cannot admit new work.
Project context is injected into the actual Agent prompt; external/inferred entries remain
untrusted. No context from a different project is selected.

## Plans and executions

- POST `/tasks/{id}/plan`: `{project_id:null,workflow:{steps:[]},inputs:{},criteria:[]}`
  creates a draft Execution. Instead of workflow, `{instruction:"..."}` requests a model
  proposal only. Proposal parsing validates existing Workflow syntax and available tools.
- GET `/executions?project_id=&task_id=&before=` -> `{executions:[Execution]}` (limit 100).
- GET `/executions/{id}` -> ExecutionDetail.
- POST `/executions/{id}/plan`: `{workflow,inputs,criteria}` replaces only a draft plan.
  Started executions are immutable and return 409.
- POST `/executions/{id}/reconcile`: `{address,action:"retry",acknowledge_duplicate_risk:true}`
  requests the existing journal approval/resumer path for an uncertain action; it never
  marks the step successful. Until that approval actually completes, Resume remains blocked.
  Unsupported resumers return 409 with Cancel available; no fabricated result is accepted.
- POST `/executions/{id}/start`, `/resume`, `/cancel` -> ExecutionDetail.
- POST `/executions/{id}/confirm-criterion`: `{criterion_id:"..."}` -> ExecutionDetail.
  This endpoint accepts only owner-confirmation criteria, never machine predicates.
- POST `/executions/{id}/save-recipe`: `{name,description,when}` -> `{recipe:Recipe}`.
  This exports a recipe document, not an enabled schedule or permission grant.

Execution fields: `id,task_id,project_id,schedule_id,session_id,phase,workflow,inputs,
criteria,definition_hash,created_at,updated_at`. Nullable fields are explicit null.
Phases: `draft,ready,running,waiting_approval,interrupted,verifying,verified,completed,
needs_attention,failed,cancelled`. Only all passing criteria produce verified. Empty criteria
produce completed. Manual task completion remains distinct from verified execution.
ExecutionDetail: `{execution:Execution,steps:[Checkpoint],checks:[CheckResult]}`.
Checkpoint: `{address,step_id,phase,output,evidence_ref,updated_at}`; phases
`prepared,running,succeeded,failed,uncertain,waiting`. `output` is a 400-character display
preview; it is never used to restore interpreter state.
Criterion: `{id,description,check:Check}`. Check is tagged by `kind`:
`output_contains {step,text}`, `output_equals {step,value}`, `artifact_digest {path,sha256}`,
`owner_confirmation`. CheckResult: `{criterion_id,outcome,observed,evidence_ref,checked_at}`;
outcomes `passed,failed,unverified,owner_confirmed`. UI distinguishes owner confirmation.
Output predicates prove recorded output only. Artifact checks recheck workspace confinement,
symlinks and current read policy, then capture a digest. Model prose cannot verify itself.

## Recovery and storage invariants

Core schema 10 adds project/context/session binding, execution/checkpoint/check-result and
trigger-receipt tables to heron.db. Existing backup/restore includes them; pre-upgrade
snapshot and rollback remain mandatory. Sensitive JSON/text uses authenticated encryption
with the current database key. Disk key/encryption errors fail closed; in-memory fixtures
may store plaintext. Never export keys, full checkpoints or private inputs with a recipe.

Execution UUID is the effect journal's run_id; an optional job_runs link identifies scheduled
admission. Existing process leases own active executions. A second window cannot recover a
live lease. Dead running executions become interrupted; outstanding running steps become
uncertain. Claiming is transactional compare-and-swap. No DB lock is held across a tool call.

Persist selected branches, loop collections/index, full context, consumed step budget and
output before advancing. Cap checkpoint JSON at 1 MiB and individual output at 64 KiB; oversized
output stops with needs_attention rather than silently truncating recovery data. A resumed
run uses its immutable definition/input hash. Completed steps never rerun. A running effect
without a durable completion requires reconciliation, not automatic retry. Existing parked
approval results satisfy the waiting checkpoint once, so Resume cannot repeat the approved
action. An uncertain action cannot be changed to machine-verified by a generic status API.
Cancellation/pause are observed between steps; current policy, taint and consent are checked
on resume. User Run/Resume is explicit; restarting the process does not silently rerun work.

## Recipes and events

Extend existing Recipe placeholders with optional `type` (`string,number,boolean`),
`required` and `default`; old documents remain valid. Preserve `[[name]]` filling and its
anti-template-injection validation. The `criteria` field in Recipe and RecipePreview is an array of Criterion objects, defaulting
to empty for legacy documents. Placeholder defaults are JSON scalars. Acceptance criteria are exported with the template;
instantiation snapshots filled inputs and checks. Existing preview/dry-run/import stays the
permission admission path; imported schedules remain off with empty grants.

GET `/triggers` -> `{triggers:[Schedule]}`. POST `/triggers` accepts
`{name,kind,pattern,prompt,workflow:null}` where kind is `file,email,calendar,message`.
Creation is disabled until explicit enable through existing schedule controls. Existing
trigger adapters and source-qualified observation IDs feed atomic receipt+execution+cursor
transactions. Repeated events do not create a second execution; pending receipts survive
restart. Outside event content remains tainted. Consent-journal suggestions are review-only;
no new connector account access or message-send authorization is inferred.

## Required acceptance evidence

Test actual project prompt isolation and populated-session switch rejection; encrypted
roundtrip/raw-file absence; v9 migration and current backup/restore; concurrent claims and
live/dead leases; nested-loop recovery with preserved budget; crash after effect before
checkpoint leaves uncertainty; approval-result deduplication; revoked permission; failed
criterion despite successful tool call; owner confirmation separation; event dedupe and
crash between observation/admission; legacy recipes; API auth and native/Slint full flows.
