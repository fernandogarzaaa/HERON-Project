# Slopguard: Heron does not install packages that do not exist

## The problem

A language model invents a package name. An attacker registers that name with harmful code. A
person, or an agent acting for one, installs it. This is slopsquatting. Telling the model to be
careful does not fix it, so the check is made where installs happen.

## What Heron does

1. Before a shell command runs, Heron finds the install commands in it: `npm install`, `npm exec`,
   `npx`, `pnpm add`, `yarn add`, `bun add`, `pip install`, `pipx`, `uv add`, `uvx`, `cargo add`,
   `cargo install`, and their variants.
2. An install asks you every time, naming the packages. Only "Always allow" given on an install's own card ends that for
   the same program. The checks below still run.
3. Each name is looked up in its public registry (npm, PyPI, crates.io).
   - **HALLUCINATED**: it does not exist. The command does not run, even if you approved it.
   - **SUSPICIOUS**: it exists but is very new, little used, or named like a popular package. The
     command runs, because you approved it, and Heron is told to tell you about the package.
   - **SAFE**: it is well known, or shows none of those signs.
4. Every verdict goes to the audit log (`heron audit`) and every lookup to the list of outbound
   destinations (`heron egress`).
5. If the registry cannot be reached, the command does not run.

## What it leaves alone

- Installs from a lockfile or requirements file (`npm ci`, `pip install -r`), local paths, git
  addresses and archives.
- Packages from another registry, named on the command line, in the environment, or in `.npmrc`,
  `pip.conf` or `pyproject.toml`. Heron does not send those names to a public registry.
- A tool the project already has in `node_modules/.bin`, run with `npx`.

It catches a model's mistakes. It reads installs inside `bash -c` and `eval`, but not one hidden in a
script file or a variable. The shell sandbox and permissions still apply to those.

## Try it

```sh
heron slopguard express                  # exit 0
heron slopguard some-invented-name       # exit 2
heron slopguard requests --registry pypi
heron slopguard serde --registry crates
cargo test --lib slopguard -- --ignored  # the real registries
```

The scoring comes from the standalone
[slopguard](https://github.com/fernandogarzaaa/slopguard).
