# CLAUDE.md

> Stacks on the workspace root `CLAUDE.md`, which loads by itself. Only what the code does not show.

Drop-in git hooks (AI code review, commit message generation and validation, pre-push secret scan) backed by Claude, OpenAI or Ollama. Public, MIT, plain Bash with `curl` and `jq`.

## Run and check

```
./scripts/test.sh                 # all hooks in dry run, no API calls
./scripts/test.sh pre-commit      # one hook
shellcheck -x hooks/**/*.sh scripts/*.sh
```

CI also runs the tests on macOS, an install and uninstall round trip, and `scripts/demo.sh`.

`scripts/install.sh` installs into the repo of the current directory, so running it from inside this clone hooks the clone. Try it from a scratch repo, with the clone's path as the argument.

## Not visible in the code

- `main` is a release channel: the README one-liner (`scripts/get.sh`) installs from it. pre-commit framework users pin a tag (`rev:` in the README), so a fix reaches them only once it is tagged and released.
- Nothing is on npm; `package.json` is metadata only.
- The README demo SVGs are rendered from `docs/demo/demo.json` (lines copied from `./scripts/demo.sh` output) with svg-forge: `forge.py --kind typing --timing long --width 880 --theme both`.
- The How It Works flowchart comes from `docs/diagrams/hook-flow.yaml` (orrery, command in its header). It quotes the pattern count and the 5 MB default, so re-render when a hook's outcome, provider call or those numbers change; `orrery verify` checks its `evidence:` lines.

## Gotchas

- `AI_HOOKS_DRY_RUN=1` skips every provider call and the tests rely on it; honor it in any new hook. pre-push calls no model: dry run skips only its dependency audit, and a secret still blocks.
- Scripts keep LF endings and the executable bit in git. This is a Windows machine and CI never runs `chmod`.
- A new hook or script goes into `scripts/test.sh` and the README hooks table. CI finds the files by scanning.
- A new hook option goes into `.ai-hooks.example.yml` with a comment: that file is the config contract users copy.
- `SECRET_PATTERNS` and `SECRET_NAMES` in `security-scan.sh` are parallel arrays. After a pattern change, run `./scripts/benchmark.sh --gitleaks --noise` and update `docs/benchmark.md` and the README numbers from its output.
- Under the pre-commit framework hooks get no git stdin or `$2`: pre-push reads `PRE_COMMIT_FROM_REF` and `PRE_COMMIT_TO_REF` (`PRE_COMMIT_LOCAL_BRANCH` on a first push), prepare-commit-msg reads `PRE_COMMIT_COMMIT_MSG_SOURCE`.
- Keep the first-push and new-branch cases (remote sha all zeros) in `test.sh`; a scan bug shipped where they were missing.

## Rules here

- `hooks.pre-push.ignore` ships empty: a default entry would silently shrink the secret scan for every user.
- Provider keys come from environment variables only (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`), never from config files or examples. The Ollama host is not a secret: `OLLAMA_HOST` wins over `ollama.host` in the config, and the config value is read only when it is a loopback address.
