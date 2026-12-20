# AGENTS.md

Rules for automated contributors working in this repository. The project is a single-shot
backup container: one POSIX `sh` script, one `Dockerfile`, one workflow, two mirrored docs.

## Ground rules

- **Never push to `main`.** Branch, commit, open a PR, and let the maintainer review and merge.
- One topic per PR, small diffs. A fix that needs a second unrelated change is two PRs.
- Commits, PR bodies, code comments and repository documentation are **English**. Only the
  conversation with the maintainer is German.
- PR body structure: *Why* → *What changed* → *Verification* → *Out of scope*. In *Verification*
  state what was actually executed, and say plainly what could not be executed here.

## Layout

| Path | Purpose |
|------|---------|
| `export-and-upload.sh` | The entire job: validate config, `bw` login/unlock/export, optional `.7z`, `rclone` upload, retention. |
| `Dockerfile` | Pinned base images, the `bw-cli` stage that builds the Bitwarden CLI from source, license files under `/usr/share/licenses/`, non-root user `app` (uid/gid `10001`, `HOME=/home/app`). |
| `tests/harness.sh`, `tests/shims/` | The smoke-test suite and its `bw`/`7z`/`rclone` stand-ins. |
| `.github/workflows/build.yml` | PR build + smoke test + harness; publish on `main` (`:dev`) and `v*` (`vX.Y`, `latest`); sync `DOCKERHUB.md` to Docker Hub from `main`. |
| `README.md`, `DOCKERHUB.md` | Mirrored documentation — see *Documentation* below. |
| `THIRD-PARTY-NOTICES.md` | License, copyright notice and source of every bundled third-party component, plus the license texts they do not ship themselves; copied into the image. |

## Behaviour contract

These properties are what the tests encode. Do not weaken them to make something pass:

- **Exit `0`** means the backup is in the destination. A failing retention/cleanup step prints a
  warning and still exits `0` — it must not turn a good backup into a failed run.
- **Any other exit code** means no backup was uploaded. The script's own checks exit `1`; a failing
  `bw`, `7z` or `rclone` command stops the run through `set -e` with that command's own exit code.
  That pass-through is deliberate (rclone's codes tell a temporary from a fatal error): do not
  normalize it to `1`. The one exception to "no backup" is a container killed (`137`) after the upload.
- **Retention must never delete the file written by the current run**, regardless of what
  modification time the remote reports. Both `.json` and `.7z` backups are rotated in one pass.
- The exported JSON is **parsed** (`node`) before upload and must contain an `items` array; an
  empty vault is a warning, not an error. In archive mode the `.7z` is verified with `7z t`.
- `CLEANUP_MIN_AGE` must match `<number><unit>` (`30d`, `12h`, `1w`) and is validated **before**
  any network call.
- The plaintext export goes to `/tmp` with `umask 077` and is removed after archiving — that is a
  normal `rm`, never describe it as a secure erase.

## Portability

- The script runs under BusyBox `ash` in the image: **POSIX `sh` only**. No `[[ ]]`, no arrays, no
  `pipefail`, no `set -o`.
- `shellcheck -S style export-and-upload.sh tests/harness.sh tests/shims/*` must stay clean apart
  from the two known SC2155/SC2046 notes on the `bw unlock` line. That `export VAR=$(…)` masking is
  deliberate: it lets the script print its own "Unlock failed" message.
- `actionlint` on `.github/workflows/build.yml` must stay clean.

## Before opening a PR

```bash
sh tests/harness.sh          # 52 assertions, needs node; retention cases skip without rclone
sh -n export-and-upload.sh
shellcheck -S style export-and-upload.sh tests/harness.sh tests/shims/*
```

- If the harness itself changed, check that it still **fails** on a deliberately broken script.
- If `Dockerfile` or the workflow changed, read the PR's CI run to completion: it builds the image
  and runs the harness *inside* it, which is the only real proof that the image still works.

## Dependencies

- Pins live **only** in `Dockerfile`: the `node` and `rclone/rclone` base images and the Bitwarden
  CLI source tarball (`BW_CLI_VERSION` with its `--checksum=sha256:…`). Do not repeat the version
  numbers in docs or comments: Dependabot rewrites only the `FROM` lines, and a copy elsewhere
  goes stale with its next PR. A Dependabot PR is complete when CI is green.
- The Bitwarden CLI is **built from source as the GPL-only `oss` variant** in the `bw-cli` stage.
  Never go back to `npm install -g @bitwarden/cli`: the npm package (and the `npm-build`/`bw-bit`
  release assets) is the `bit` variant, which bundles Bitwarden-licensed modules and the
  proprietary `commercial-sdk-internal`, neither of which may be redistributed. The `bw-oss`
  release binaries are glibc builds and do not run on Alpine. The smoke test fails if
  `commercial-sdk-internal` shows up in the installed CLI.
- The final stage (`runtime`) runs `apk upgrade`, and the workflow builds it with
  `no-cache-filters: runtime`, so every build picks up Alpine security fixes that the `node` base
  image does not carry yet. Keep both: without the filter the cached layer keeps the old packages.
  The smoke test fails if the image still has pending Alpine updates.
- rclone is consumed through a **`FROM … AS rclone` stage**, not `COPY --from=rclone/rclone:tag`:
  Dependabot only tracks `FROM` lines. Do not "simplify" it back.
- Dependabot (`.github/dependabot.yml`) covers the `docker` and `github-actions` ecosystems weekly, grouped; actions only once a release is 7 days old (`cooldown`). The CLI pin
  is invisible to it — bump it by hand: set `BW_CLI_VERSION`, replace the checksum with
  `curl -fsSL https://github.com/bitwarden/clients/archive/refs/tags/cli-v<version>.tar.gz | sha256sum`,
  and verify the flags the script uses against the new build (`config server`, `login --apikey`,
  `unlock --passwordenv … --raw`, `export --output … --format json --session …`, `logout`).
- **Third-party notices:** when a change adds, removes or replaces a shipped component — a `FROM`
  line, an `apk add` package, a new runtime dependency of the Bitwarden CLI, or a base-image bump
  that changes `apk list -I` — update `THIRD-PARTY-NOTICES.md` in the same PR. The smoke test
  fails when an installed Alpine package's origin (the `{…}` in `apk list -I`) is not named in the
  file, which is how a base-image bump that brings in a new package shows up. Take copyright
  lines and license texts from the upstream source at the shipped version, never from memory. MIT,
  BSD and ISC need the copyright notice, GPL-2.0, MPL-2.0 and Apache-2.0 the license text. Keep
  the file name: `.dockerignore` excludes every other `*.md`, and the smoke test checks the file
  in the image. README and DOCKERHUB only link to it.

## Documentation

- `README.md` and `DOCKERHUB.md` mirror these sections: intro, *Features*, *Requirements*
  (with *Image tags*), *Environment Variables*, *What a run does*, *Security Considerations*,
  *License*. Patch **both**, and prove the shared sections identical with this check (bash; no
  output means identical):

  ```bash
  sec() { awk -v h="$2" '$0 == h { on = 1; lvl = index(h, " ") - 1; print; next }
    on && /^#+ / { if (index($0, " ") - 1 <= lvl) exit } on' "$1"; }
  for s in '## Features' '## Requirements' '## Environment Variables' '### What a run does' \
           '## Security Considerations' '## License'; do
    diff <(sec README.md "$s") <(sec DOCKERHUB.md "$s") > /dev/null || echo "differs: $s"
  done
  intro() { sed -n '2,/^## /p' "$1" | grep -v -e '^> ' -e '^- \*\*Source code' | cat -s; }
  diff <(intro README.md) <(intro DOCKERHUB.md) > /dev/null || echo "differs: intro"
  ```

- Every documented command must actually run: extract the ```bash blocks, `sh -n` them, and execute
  the `docker run` blocks against a stub `docker` that prints its argv. A `#` comment inside a
  backslash continuation silently truncates the command.
- Actions are pinned to a full commit SHA with the release as a trailing comment (`uses: owner/action@<sha> # vX.Y.Z`), because a tag can be moved and the jobs hand `DOCKERHUB_TOKEN` to these actions. A new action gets the same form: resolve the release tag with `gh api repos/<owner>/<action>/commits/<tag> --jq .sha`. Bumps arrive as Dependabot PRs that update the SHA and the comment together. Read the action's release notes before merging a major bump, and check that the workflow still parses (`actionlint`).
- The AI disclosure is the note under the intro: "This project is developed with AI coding agents." It
  is a GitHub `> [!NOTE]` alert in README and a `> **Note:**` blockquote in DOCKERHUB, because Docker
  Hub does not render alerts. It names no assistant, so it stays true whichever agent works on the
  project. Keep it in both files. The only other intentional difference in the intro is DOCKERHUB's
  "Source code, issues and full documentation" link to the GitHub repository, which README does not need.
- The `dockerhub-description` job copies `DOCKERHUB.md` into the Docker Hub description on every push to `main`
  (or a manual run on `main`). Docker Hub truncates above 25000 bytes, and the License section is at the end
  of the file, so the smoke job fails when `DOCKERHUB.md` grows past that.
- `.dockerignore` is not `.gitignore`: it only keeps files out of the build context.

## Security

- Never commit secrets, tokens, vault exports, real hostnames or `.env` files.
- Keep `USER app` and `HOME=/home/app`: the Bitwarden CLI writes its session/config there.
- Docker Hub publishing uses the repository secrets `DOCKERHUB_USERNAME` / `DOCKERHUB_TOKEN`;
  GHCR uses the built-in `GITHUB_TOKEN`. The description sync reuses `DOCKERHUB_TOKEN`, so that
  token needs the read/write/delete scope.
  Never echo them, never ask for them in chat.
