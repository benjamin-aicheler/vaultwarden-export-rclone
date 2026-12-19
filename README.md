# Vaultwarden Export & Rclone Upload

This Dockerized tool exports your Vaultwarden (Bitwarden) vault as JSON, optionally packs it into a password-protected `.7z` archive, checks the result and uploads it to any storage backend supported by [rclone](https://rclone.org/).

## Features

- **Automated Export**: Uses the official `@bitwarden/cli` to securely log in, unlock, and export your vault.
- **Universal Storage**: Uses `rclone` under the hood, supporting 40+ cloud storage products (S3, WebDAV, SMB, Google Drive, OneDrive, Nextcloud, etc.).
- **Checked Before Upload**: The exported JSON is parsed and, in archive mode, the `.7z` is verified with `7z t` before anything leaves the container — a broken export never replaces a working backup.
- **Automatic Cleanup**: Rotates `.json` **and** `.7z` backups older than `CLEANUP_MIN_AGE`; the backup written by the current run is always kept.
- **Lightweight**: Built on Alpine Linux.

## Requirements

You will need the following information from your Vaultwarden / Bitwarden to complete the setup:
1. Vaultwarden URL (`BW_HOST`)
2. Bitwarden API Key (Client ID `BW_CLIENTID` & Client Secret `BW_CLIENTSECRET`) - found in Account Settings -> Security -> Keys.
3. Master Password (`BW_PASSWORD`)

### Image tags

Images are published to Docker Hub (`benjaminaicheler/vaultwarden-export-rclone`) and to `ghcr.io/benjamin-aicheler/vaultwarden-export-rclone`, both as multi-arch images (`linux/amd64`, `linux/arm64`):

| Tag | Meaning |
|-----|---------|
| `latest` | Last release, same image as the highest `v<X.Y>`. Only moved by a `v*` tag, so it never jumps between releases by itself. |
| `dev` | Current `main` on every push. Built and smoke-tested, but not a release. |
| `v<X.Y>` | One release, e.g. `v2.8`. The image tag is the git tag, published verbatim. |
| `sha-<short>` | One specific commit, for pinning a deployment. |

Use `latest` for scheduled backups and pin `sha-…` if you need the exact build to be reproducible.

## Environment Variables

| Variable | Description | Default | Required |
|----------|-------------|---------|----------|
| `BW_HOST` | URL of your Vaultwarden instance (e.g., `https://vault.example.com`) | | Yes |
| `BW_CLIENTID` | Bitwarden API Client ID (`user.xxxxxxxx`) | | Yes |
| `BW_CLIENTSECRET` | Bitwarden API Client Secret | | Yes |
| `BW_PASSWORD` | Master password to unlock your vault | | Yes |
| `RCLONE_DEST` | Rclone destination string (e.g., `mysmb:vaultwarden`). Also configure any required `RCLONE_CONFIG_*` vars. | | Yes |
| `RCLONE_CONFIG_*` | Any Rclone configuration parameters (e.g. `RCLONE_CONFIG_MYSMB_TYPE=smb`) | | No |
| `CLEANUP_MIN_AGE` | Number plus unit (`30d`, `12h`, `1w`, `2M`, `1y`), validated before the run starts. Backups older than this are deleted via rclone `--min-age`; both `.json` and `.7z` backups are rotated. | `30d` | No |
| `ARCHIVE_PASSWORD`| If set, the exported JSON will be compressed and encrypted into a `.7z` archive using this password and AES-256 encryption. | | No |
| `SMB_PATH` | *Deprecated.* Use `RCLONE_DEST` instead. | | No |

*Note: You must also pass your `rclone` backend configuration via environment variables (e.g., `RCLONE_CONFIG_MYREMOTE_TYPE`, `RCLONE_CONFIG_MYREMOTE_PROVIDER`, etc.) based on your desired storage format, or mount an `rclone.conf` file.*

## Usage Guide

The container is designed to run once, execute the export and upload, and then exit. It is perfect for scheduling via cron or a scheduler like [Ofelia](https://github.com/mcuadros/ofelia).

### What a run does

1. Validates the configuration (`BW_*` variables, `RCLONE_DEST`, `CLEANUP_MIN_AGE` format) before anything touches the network.
2. Logs in with the API key, unlocks the vault and exports it to `/tmp` with mode `0600`.
3. Parses the export and, in archive mode, creates the `.7z` and verifies it with `7z t`.
4. Uploads the file with `rclone copy`.
5. Deletes backups older than `CLEANUP_MIN_AGE` — both formats, never the file written by this run.

**Exit codes:** `0` means the backup is in the destination; a failed retention step only prints a warning, and a destination that cannot delete does not turn a good backup into a failed run. Any other code means the run failed and no backup was uploaded. The script's own checks (configuration, unlock, export validation, archive verification) exit with `1`; when `bw`, `7z` or `rclone` itself fails, the run stops with that tool's exit code (for example `5`, rclone's code for a temporary error). A killed container exits with `137` (see *Security Considerations*); if it was killed during the retention step, the backup had already been uploaded.

### 1. Example: Docker Compose with SMB (Samba/Windows Share)

```yaml
services:
  vaultwarden-backup:
    image: benjaminaicheler/vaultwarden-export-rclone:latest
    environment:
      # --- Vaultwarden Settings ---
      - BW_HOST=https://vault.example.com
      - BW_CLIENTID=user.xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
      - BW_CLIENTSECRET=your_client_secret
      - BW_PASSWORD=YourMasterPassword123
      
      # --- Backup Settings ---
      - CLEANUP_MIN_AGE=30d
      - RCLONE_DEST=mysmb:vaultwarden
      
      # --- Rclone SMB Configuration ---
      - RCLONE_CONFIG_MYSMB_TYPE=smb
      - RCLONE_CONFIG_MYSMB_HOST=192.168.1.10
      - RCLONE_CONFIG_MYSMB_USER=your_smb_user
      - RCLONE_CONFIG_MYSMB_PASS=your_obfuscated_smb_password # Important! See rclone docs on 'rclone obscure'
      - RCLONE_CONFIG_MYSMB_DOMAIN=WORKGROUP # Optional
```

#### Rclone Backend Configuration

Use environment variables to configure Rclone backends dynamically without needing a configuration file.

**Example for an SMB backend:**
```bash
docker run --rm \
   -e BW_HOST=https://vault.example.com \
   -e BW_CLIENTID=user.xxxxxxxx \
   -e BW_CLIENTSECRET=your_client_secret \
   -e BW_PASSWORD=YourMasterPassword \
   -e RCLONE_CONFIG_MYSMB_TYPE=smb \
   -e RCLONE_CONFIG_MYSMB_HOST=192.168.1.100 \
   -e RCLONE_CONFIG_MYSMB_USER=myuser \
   -e RCLONE_CONFIG_MYSMB_PASS="$(rclone obscure 'yourpassword')" \
   -e RCLONE_DEST=mysmb:backup_folder \
   benjaminaicheler/vaultwarden-export-rclone:latest
```

### Encryption and Archiving

If you wish to securely compress and password-protect your Vaultwarden export before uploading it, you can provide the `ARCHIVE_PASSWORD` environment variable.

```bash
# add the BW_* and RCLONE_CONFIG_* variables of your setup as well
docker run --rm \
   -e ARCHIVE_PASSWORD="your-strong-archive-password" \
   benjaminaicheler/vaultwarden-export-rclone:latest
```

When this variable is provided, the script uses `7zip` to create an AES-256 encrypted `.7z` archive containing the vault export instead of uploading plain `.json` files.

**Restoring from an encrypted archive:**
You can use standard unarchiving tools like `7z` to extract the JSON locally:
```bash
7z x -p"your-strong-archive-password" vault-export-YYYY-MM-DD_HHMMSS.7z
```

*Note: Bitwarden's JSON export contains your items, folders and collections, but **not** file attachments. Back those up separately if you rely on them.*

### 2. Example: Running as a Cron Job

You can set it up via `crontab` on your host machine to run nightly.

Save your variables in a `.env` file (`/opt/vaultwarden-backup/.env`) and run:
**(Run the backup every day at 3:00 AM)**

```bash
0 3 * * * docker run --rm --env-file /opt/vaultwarden-backup/.env benjaminaicheler/vaultwarden-export-rclone:latest
```

## Security Considerations

- The container requires your **Master Password** and **API credentials** in plaintext as environment variables in order to perform an automated export.
- **Security Warning:** By default, the exported JSON file is **UNENCRYPTED**. We highly recommend setting the `ARCHIVE_PASSWORD` environment variable to encrypt your backup before it is uploaded. Regardless, ensure your `rclone` destination is secure.
- `ARCHIVE_PASSWORD` is passed to `7z` as a command-line argument, so it is visible in `/proc/<pid>/cmdline` inside the container for as long as the archive is being written. 7-Zip provides no other way to supply a password, so this is documented rather than worked around: keep the container's process namespace private and run it on a host you trust.
- The export is written to `/tmp` inside the container with mode `0600` (`umask 077`). Removing it after archiving is a normal `rm`, not a secure erase — blocks can survive in the container's copy-on-write layer.
- The export and the CLI's login state are removed when the script exits, also after an error. A run that is **killed** skips that cleanup: the script is the container's PID 1 and does not handle `SIGTERM`, so `docker stop` lets the current run continue and sends `SIGKILL` once the stop timeout (10 s by default) expires. The plaintext export (or the archive) and the CLI state under `/home/app` then stay in the container's writable layer until the container is removed. Run the container with `--rm`, as in the examples above, and run `docker rm` on any container you had to stop. Anyone who can read that layer can already read the credentials with `docker inspect`, so it needs the same protection as your `.env` file.
- Always ensure your `.env` files or `docker-compose.yml` configs are strictly secured (e.g., `chmod 600`) and owned by `root`/your admin user only.
- The container runs as the unprivileged user `app` (uid/gid `10001`, `HOME=/home/app`). The Bitwarden CLI needs that home for its configuration; if you bind-mount a directory instead of using an rclone backend, it must be writable for uid `10001`.
- Consider utilizing a dedicated read-only/backup account in Vaultwarden if practical.

## AI Disclosure

This project was refactored and documented in partnership with **Ikaros**, an agentic coding assistant running on Hermes Agent by Nous Research. All architectural choices, code styles and features (such as the retention filter chain, the export validation and the non-root image) were developed with AI pair programming and reviewed before every merge. Later changes, such as building the Bitwarden CLI from source, were also made with **Claude Code** by Anthropic.

## Development

The repository is small on purpose: one POSIX `sh` script, one `Dockerfile`, one workflow.

- `export-and-upload.sh` — the whole job. Runs under BusyBox `ash` in the image, so keep it POSIX (no bashisms). `shellcheck -S style export-and-upload.sh` is expected to stay silent apart from the two known SC2155/SC2046 notes on the `bw unlock` line, whose status masking is deliberate (it is what makes the `if [ -z "$BW_SESSION" ]` check work).
- `tests/harness.sh` — 15 scenarios against the script with shimmed `bw`/`7z`/`rclone` (`tests/shims`). Run it before touching the script:

  ```bash
  sh tests/harness.sh
  ```

  It needs `node` (the export is validated with it) and uses a real `rclone` when one is installed; without rclone the two retention cases report `skip`. The script's `/tmp` export files must be cleaned up after every case, which the harness asserts.
- `.github/workflows/build.yml` — on every pull request: amd64 build, image smoke test (tooling, entrypoint) and the harness **inside the built image**. On `main` and on `v*` tags: multi-arch build pushed to Docker Hub and GHCR (`main` → `dev`, tag → `v<X.Y>`, `latest`). On `main`, `DOCKERHUB.md` also becomes the Docker Hub description; pull requests check that it stays under Docker Hub's 25000-byte limit.
- Base images and the Bitwarden CLI are pinned (`node:26.15-alpine`, `rclone/rclone:1.76.1` as a build stage so Dependabot sees it, and the Bitwarden CLI source tarball `cli-v2026.11.1` with its sha256). The CLI is built from source as the GPL-only `oss` variant, because the `@bitwarden/cli` package on npm bundles Bitwarden-licensed and proprietary modules that may not be redistributed. Dependabot opens weekly PRs for the base images and for the actions used in the workflow; the CLI pin is a manual bump (`BW_CLI_VERSION` and its checksum in the `Dockerfile`).
- `README.md` and `DOCKERHUB.md` share their intro, features, env table, "What a run does", image tags and security sections — change both, and keep the shared sections identical.
- Commits and documentation are English. `AGENTS.md` holds the rules for automated contributors.

## License

Copyright 2025–2026 Benjamin Aicheler

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<https://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, **WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND**, either express or implied. See the License for the specific language governing permissions and limitations under the License.

Use at your own risk: verify that a restore works before you rely on the backups. The full license text is in `LICENSE`.

### Third-Party Licenses

The Apache-2.0 license above covers only the files of this repository. The image also contains third-party programs under their own licenses. `export-and-upload.sh` runs them as separate commands; shipping them side by side in one image is an aggregate and does not change the license of either side.

| Component | License | Source of the shipped version |
|-----------|---------|-------------------------------|
| [Bitwarden CLI](https://github.com/bitwarden/clients/tree/main/apps/cli) (`bw`) | GPL-3.0, built from source as the GPL-only `oss` variant. License texts in `/usr/share/licenses/bitwarden-cli/`. Its npm runtime dependencies are under permissive licenses (mostly MIT, ISC, BSD, Apache-2.0). | Tag `cli-v<BW_CLI_VERSION>` of [bitwarden/clients](https://github.com/bitwarden/clients), unmodified, built by the `bw-cli` stage of the `Dockerfile` |
| [Node.js](https://github.com/nodejs/node) | MIT (with bundled components under other permissive licenses) | Tag `v<version>` (`node -v`) |
| [npm](https://github.com/npm/cli), bundled with Node.js | Artistic-2.0 | Tag `v<version>` (`npm -v`) |
| [rclone](https://github.com/rclone/rclone) | MIT | Tag `v<version>` (`rclone version`) |
| 7-Zip, Alpine package `7zip` | LGPL-2.1-or-later, some parts BSD-3-Clause and BSD-2-Clause. License information in `/usr/share/licenses/7zip/`. The package is built without the RAR codec, so the unRAR restriction does not apply. | [Alpine aports](https://gitlab.alpinelinux.org/alpine/aports), package `7zip` |
| [Alpine Linux](https://alpinelinux.org/) base system (BusyBox, musl, apk-tools, OpenSSL, libgcc/libstdc++, CA certificates, …) | Per package, mainly GPL-2.0, MIT, Apache-2.0, LGPL-2.1 and MPL-2.0. `apk list -I` inside the container prints the license of every installed package. | [Alpine aports](https://gitlab.alpinelinux.org/alpine/aports), branch `<major.minor>-stable` matching `/etc/alpine-release` |

The versions are pinned in the `Dockerfile` of the matching release of this repository. Apart from the Bitwarden CLI, every component is an unmodified upstream build taken from the official `node` and `rclone/rclone` images or from Alpine's package repository. The complete corresponding source of the GPL and LGPL components is published by their upstream projects at the locations listed above.

Bitwarden is a trademark of Bitwarden, Inc. This project is not affiliated with Bitwarden, Inc. or with the Vaultwarden project.
