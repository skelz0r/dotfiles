# Development Guidelines

## Commands

- Install dotfiles: `./install.sh`
- Preview install: `./install.sh --dry-run`
- Health check: `dotfiles-health`
- Compare with local: `dotfiles-diff`
- Tests of a diff: `dotfiles-test --changed origin/master`
- All tests: `dotfiles-test` (or `dotfiles-test lint|smoke|tests`)
- Sync to new machine: `migration --local user@host`

## Code Style

- Shebang: `#!/usr/bin/env bash` for all shell scripts
- Use `set -euo pipefail` in scripts
- All scripts must have `--help` / `-h` option
- Use functions for reusable logic
- Quote all variables: `"$var"` not `$var`
- Use `[[ ]]` instead of `[ ]` for tests
- Use `$(command)` instead of backticks
- Prefer `$HOME` over `~` in scripts
- All files must end with a newline
- No trailing whitespace

## Shell Scripts Guidelines

- Add colors for user-facing output (use RED/GREEN/YELLOW/BLUE)
- Support `--dry-run` for destructive operations
- Validate inputs before processing
- Cross-platform: support both macOS and Linux when possible
- Use `command -v` to check for command existence

## Zsh Configuration

- Keep startup fast: lazy-load heavy tools (nvm, pyenv, rbenv)
- Cache prompt info per directory change, not per prompt
- Use `typeset -U path` to avoid PATH duplicates
- Local customizations go in `*.local` files

## Vim Configuration

- Plugins managed via Vundle
- LSP via coc.nvim
- Local customizations in `~/.vimrc.local`

## Git

- Use `git mv` when moving files to preserve history
- Atomic commits: one logical change per commit
- Commit message format: imperative mood, concise summary

## Testing Changes

Before committing:
1. Run `dotfiles-test --changed origin/master`: only the lint, smoke
   and behaviour tests the diff touches, everything when in doubt; the
   full suite (`ci-slot run -w 6 -n dotfiles-test --timeout 15m --
   dotfiles-test`) runs in the CI each night
2. Open new terminal to test zsh config
3. Run `dotfiles-health` to verify dependencies
4. Run `dotfiles-diff` to review changes

Behaviour tests exist only where a bug costs data or exposure
(install.sh, migration, upload-assets prepare, gh-media-log purge,
tidy-commits, agentic-review publish, review-watch and review-dispatch,
pre-manual-review-pr media downloads,
ci-watch and ci-dispatch, dispatch-outcomes,
blocked-calls items opened, kept archived or reopened,
unfiltered-calls history learned, items opened and expired queries read again,
block-secrets, block-hook-bypass, block-plan-only and
block-navette-info-handback hooks, global
git hooks, herdr-dispatch queue, answers and VERSION bump,
fanout-gate admission and release of fan-out sessions, new tabs and Claude accounts,
the account dclaude picks for a folder,
cve-watch outbound requests, memory and version commands, meeting-watch renames and
what it lists, the corrections workflow-metrics hands to correction-watch, the step it
counts a Codex review for and its usage limit pauses, rubocop-ratchet quotas,
the opt-in of the global RuboCop cops, the keychain entry, throttle
and token handling of ai-usage, dotfiles-test's selection of
the tests of a diff);
the other scripts are covered by lint and `--help` smoke tests. Tests
go through the CLI boundary with a sandboxed HOME and stubbed external commands (see test/helpers.bash).
