# CI

Woodpecker runs the workflows in `.woodpecker/`. Pull requests and pushes to
`master` trigger them; other branch pushes do not, since their pull request
covers them.

| Workflow | Runs when | What it checks |
| --- | --- | --- |
| `lint` | Every change | shellcheck, Codex config, macOS pipeline policy, script specs in `tests/` (parallel) |
| `build` | Emacs/Neovim build inputs change | Emacs source build + Spacemacs load (`ci/spacemacs-smoke.sh`), Neovim source build (per-step path filters) |
| `layers` | Layer installer inputs change | Grouped fast layers + parallel heavy layers in the CI image, with per-step path filters |
| `noadmin` | NO_ADMIN-exercised inputs change | `NO_ADMIN=true` installs without sudo (`system-prereq`, `r`, `latex_tooling`, `neovim`), with per-step path filters |
| `macos` | Setup files change on `master` (never PRs) | Full isolated setup on a Mac runner ([MACOS_CI.md](MACOS_CI.md)) |
| `notify` | After `lint` (and whichever others ran) | Discord status, read from the workflows' GitHub commit statuses (`ci/notify-discord.py`) |
| `renovate` | `renovate` cron | Dependency update PRs |

Path filters are in each workflow's `when:` block as well as individual steps in
`build`, `layers`, and `noadmin`, so single-layer changes (for example
`requirements.txt`, `nvim/**`, `.spacemacs`, or one Brewfile) run only the
affected jobs instead of rebuilding every language layer. Manual runs and the
weekly cron ignore path filters.

## Crons

Configured in the Woodpecker repository settings, not in Git:

| Name | Schedule (UTC) | Runs |
| --- | --- | --- |
| `renovate` | `0 14 * * 1` | `renovate` |
| `weekly` | `0 6 * * 6` | Every other workflow, ignoring path filters, to catch upstream drift |

```bash
woodpecker-cli repo cron ls jlipworth/devenv
woodpecker-cli repo cron add jlipworth/devenv --name weekly --branch master --schedule "0 6 * * 6"
```
