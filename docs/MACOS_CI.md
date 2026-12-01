# Native macOS CI

GNU_files keeps its existing Linux/container pipelines and adds a separate,
native Apple Silicon lane for the parts that Linux cannot prove. The native
lane uses a Woodpecker **local backend**, so repository commands run directly
on the Mac runner and must not be trusted with arbitrary fork code.

## Current rollout state

`.woodpecker/macos.yml` runs on pushes to `master` that touch the setup
(installer scripts, `makefile`, `versions.conf`, Brewfiles, `.spacemacs`, the
macOS CI scripts), on manual runs, and on the `weekly` cron. It never runs for
pull requests. It asks for these runner labels:

```yaml
platform: darwin/arm64
backend: local
purpose: mac-ci
```

The pipeline is also restricted to the repository's `master` branch. Pushes to
`master` are owner-controlled merges; the GitHub repo is public, so fork pull
requests must never run on this local backend.

## Safety model

`ci/macos-full-setup.sh` provides isolation that `NO_ADMIN=true` alone does not:

- creates a disposable `HOME`;
- installs the test Emacs under a disposable `EMACS_PREFIX`;
- redirects npm global installs into that disposable home;
- sets `NO_ADMIN=true`, `CI=true`, and `CI_INSTALL=true`;
- explicitly selects the Neovim source build using the runner's toolchain;
- replaces `brew` with a read-only facade;
- replaces `sudo` with a deny guard;
- deletes the workspace after the job, including on failure. Under Woodpecker
  the workspace lives in the agent's per-job directory, which the agent removes
  even when a cancelled step is SIGKILLed past the script's trap. The Go module
  cache is kept writable (`GOFLAGS=-modcacherw`) so that removal succeeds.

Homebrew dependencies are runner prerequisites. The CI job may query them, but
it cannot install, update, remove, link, or start Homebrew services. Calls such
as `brew install` and `brew bundle` in the general setup scripts are converted
to presence checks. A missing package fails the job and must be corrected by
the runner-provisioning workflow, not by weakening the CI guard.

This protects the normal `ci` account's home and the shared Homebrew prefix. It
does not make the local backend a security sandbox; that is why repository
trust and event gating remain mandatory.

`ci/validate-macos-pipeline.py` enforces the three exact runner labels, events
limited to `push`, `manual`, and a named `cron` (never `pull_request`), and the
default branch. It is run by portable lint CI, so a
change cannot silently weaken the native workflow during review. This is not
an agent-side event filter: Woodpecker must continue to require approval for
fork pipelines, and fork pipelines must never be approved while the native
agent is eligible.

## Runner provisioning and preflight

As the Homebrew owner on each runner (not the `ci` account), install whatever
the Brewfiles list that is missing, then check the result:

```bash
make macos-ci-provision   # brew bundle install --no-upgrade, then preflight
make macos-ci-preflight   # read-only check
```

Both runners (`macmini01`, `macstudio01`) carry the same labels, so a job can
land on either; provision both after a Brewfile gains an entry.

### Download caches

Each runner retains npm downloads, Cargo crate archives and Git downloads, and
opam source archives under the CI account's
`~/Library/Caches/gnu-files-ci/downloads-v1`. Override the location with
`MACOS_CI_DOWNLOAD_CACHE`. The directory is created by the CI account without
administrator access and can be deleted between runs to force fresh downloads.

These caches do not contain installed tools, compiler outputs, Cargo extracted
sources, opam switches, or Spacemacs packages. Every run still installs into a
disposable home. npm, Cargo, and opam retain their normal metadata refresh and
archive verification behavior. Cache contents are local to each runner; the
first run on each machine is cold. Spacemacs package downloads remain uncached
in this first pass.

Fresh opam installations create an empty switch, then resolve the compiler and
all OCaml tools (including the language server) in one install transaction. This
avoids building the default compiler only to replace it for tool compatibility.

The preflight requires:

- macOS and working Xcode Command Line Tools;
- Homebrew, Git, curl, and Python 3;
- every dependency declared by `brewfiles/Brewfile.*` already installed.

It is read-only. A failure names the Brewfile that runner provisioning must
satisfy.

## Full validation

The pipeline runs:

```bash
make macos-ci-setup
```

That target performs the existing `make full-setup` inside the disposable
environment, builds and installs Emacs under the temporary prefix, clones the
`jlipworth/spacemacs` `develop` and `working` branches into the temporary home,
leaves `working` checked out, and explicitly loads Spacemacs in batch mode. The
final smoke therefore exercises both the Emacs binary and the tracked
`.spacemacs` configuration without touching the runner user's personal editor
environment.

The smoke (`ci/spacemacs-smoke.sh`, shared with the Linux build workflow)
fails if Spacemacs reports any package install or load errors. If
GNU ELPA is unreachable, the GNU and NonGNU archives are fetched from a mirror
(`SPACEMACS_SMOKE_ELPA_MIRROR`, default the Tsinghua TUNA mirror) with their GPG
signatures required, so the mirror cannot substitute packages.

For one-off diagnosis, retain the workspace:

```bash
MACOS_CI_KEEP_WORKSPACE=true make macos-ci-setup
```

Set `MACOS_CI_WORKSPACE` to choose the parent directory for the generated
workspace. The script prints the retained child's path. This should not be enabled in routine CI
because Emacs builds and package downloads consume substantial disk space.

## Local guard tests

The guard behavior can be tested without performing the full setup:

```bash
./tests/ci/macos_ci_spec.sh
```

The test verifies that read-only Homebrew queries work, missing dependencies
fail, mutating commands are blocked, and the Woodpecker pipeline cannot be
widened to pull requests.

## Ownership boundaries

| Concern | Owner |
| --- | --- |
| Xcode, Homebrew, Brewfile prerequisites | Mac runner provisioning (`make macos-ci-provision`) |
| Woodpecker agent, native `plugin-git`, and labels | Homelab/macOS automation |
| Disposable setup and Spacemacs smoke | This repository |
| Runner token and credentials | Secret management, never Git |
| Widening the native pipeline's events | Explicit review; never `pull_request` |
