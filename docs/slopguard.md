# Slopguard: Heron refuses to install packages that do not exist

Built during AGENT STACK 48 (lablab.build, Dec 11-13, 2026), Team HERON,
Specialized AI Agents track.

## The problem

A language model invents a package name that does not exist. An attacker
registers that name with malicious code. A user, or an autonomous agent
acting for one, installs it. This is slopsquatting. No bug in the victim
code is exploited. The model only has to be wrong once, and the install
only has to happen once.

Telling the model to be careful does not fix this. The check belongs in
the command path, where installs actually happen, not in the prompt.

## What Heron does now

Heron is a local-first personal AI agent written in Rust. Every tool call
already passes a permission system. Slopguard adds a native Rust guard to
the shell tool:

1. Before a shell command runs, the guard parses install commands:
   `npm install`, `npx`, `pnpm add`, `yarn add`, `bun add`,
   `pip install`, `pipx`, `uv add`, `cargo add`, including chained
   commands, `sudo`, environment assignments, and `python -m pip`.
2. Each package name is checked against its live registry (npm, PyPI,
   crates.io). Signals: existence, age since first publish, weekly
   downloads where exposed, repository, description, license, version
   count, maintainer count, whether a pinned version exists, and
   typosquat similarity to the top 200 npm and PyPI packages.
3. The verdict maps onto Heron's permission system:
   - HALLUCINATED (the package does not exist): the command is blocked
     and never runs. The approval the user gave covered the command they
     saw, not a package a model invented.
   - SUSPICIOUS (exists but risky, or missing but resembling a popular
     package): installs are raised to a per-call approval that names the
     packages being checked. No standing grant covers an install.
   - SAFE: the command proceeds.
4. Every verdict is written to Heron's hash-chained audit log.
5. A registry that cannot be reached fails closed. The guard never
   invents a verdict and never silently passes.

The engine is a Rust port of the standalone slopguard
(github.com/fernandogarzaaa/slopguard), extended with crates.io. Same
signals, same weights, so a verdict means the same thing in both. No
Node subprocess: Heron stays one process.

## Try it

```sh
heron slopguard express            # SAFE, exit 0
heron slopguard expres             # SUSPICIOUS, resembles express, exit 1
heron slopguard some-invented-name # HALLUCINATED, exit 2
heron slopguard requests --registry pypi
heron slopguard serde --registry crates
```

Or ask Heron to install something. If the name does not exist, Heron
refuses and says why, and the refusal is in the audit log
(`heron audit`).

## Tests

Unit tests cover parsing across managers, version splitting, typosquat
detection, and scoring against fixed fixtures, matching the original
engine. Live registry tests are marked ignored so CI stays offline:

```sh
cargo test --lib slopguard
cargo test --lib slopguard -- --ignored   # live npm, PyPI, crates.io
```
