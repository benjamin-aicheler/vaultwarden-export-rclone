# syntax=docker/dockerfile:1

# Pinned base images: the rclone stage exists so the image reference is a real
# FROM line (Dependabot tracks those reliably, not `COPY --from=image:tag`).
FROM rclone/rclone:1.76.1 AS rclone

# Bitwarden CLI, built from source as the GPL-3.0 "oss" variant.
# The @bitwarden/cli package on npm (and the npm-build release asset) is the
# "bit" variant: it bundles modules under the Bitwarden License and the
# proprietary commercial SDK, neither of which may be redistributed in an image.
# The build output is plain JavaScript and wasm, so it runs once on the build
# host and is shared by every target platform.
FROM --platform=$BUILDPLATFORM node:26.15-alpine AS bw-cli
ARG BW_CLI_VERSION=2026.11.2
# The checksum belongs to BW_CLI_VERSION: bump both together.
ADD --checksum=sha256:2c45e1a680799c227ee742c833670c3dbaa1dc637cd3d928d56447d67fdcba78 \
    https://github.com/bitwarden/clients/archive/refs/tags/cli-v${BW_CLI_VERSION}.tar.gz /tmp/clients.tar.gz
WORKDIR /src
RUN tar -xzf /tmp/clients.tar.gz --strip-components=1 && \
    npm ci --ignore-scripts --no-audit --no-fund && \
    cd apps/cli && \
    npm run build:oss:prod && \
    mkdir -p /out/licenses && \
    npm pack --pack-destination /out && \
    cp /src/LICENSE.txt /src/LICENSE_GPL.txt /out/licenses/

# The workflow builds this stage without the build cache (no-cache-filters), so
# the `apk upgrade` below runs on every build and not only when the node base
# image itself is rebuilt.
FROM node:26.15-alpine AS runtime

# Copy the pre-compiled rclone binary and the CA bundle from the rclone image
COPY --from=rclone /usr/local/bin/rclone /usr/local/bin/rclone
COPY --from=rclone /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt

# Apply the Alpine security updates the base image does not have yet, install
# 7zip and the Bitwarden CLI built above (npm fetches its runtime
# dependencies), and keep the license texts. 7-Zip's license requires binary
# redistributions to carry its license information; Alpine ships it only in
# 7zip-doc, which is removed again after the copy. The node image has Node.js's
# LICENSE at /usr/local/LICENSE on amd64 only (arm64 is built from source and
# does not install it), so fetch the text for the installed version on every
# platform.
COPY --from=bw-cli /out/ /tmp/bw-cli/
RUN apk upgrade --no-cache && \
    mkdir -p /usr/share/licenses/node && \
    wget -qO /usr/share/licenses/node/LICENSE \
        "https://raw.githubusercontent.com/nodejs/node/$(node -v)/LICENSE" && \
    grep -q "Node.js is licensed" /usr/share/licenses/node/LICENSE && \
    apk add --no-cache 7zip 7zip-doc && \
    mkdir -p /usr/share/licenses/7zip && \
    cp /usr/share/doc/7zip/License.txt /usr/share/doc/7zip/copying.txt /usr/share/licenses/7zip/ && \
    apk del --no-cache 7zip-doc && \
    npm install -g /tmp/bw-cli/bitwarden-cli-*.tgz && \
    mkdir -p /usr/share/licenses/bitwarden-cli && \
    mv /tmp/bw-cli/licenses/* /usr/share/licenses/bitwarden-cli/ && \
    rm -rf /tmp/bw-cli && \
    npm cache clean --force

# Setup execution script
COPY export-and-upload.sh /usr/local/bin/export-and-upload.sh
RUN chmod +x /usr/local/bin/export-and-upload.sh

# Apache-2.0 section 4(a): recipients of the image get a copy of the license.
# THIRD-PARTY-NOTICES.md carries the notices and license texts that the bundled
# components do not ship themselves (rclone, the Alpine packages, ...).
COPY LICENSE THIRD-PARTY-NOTICES.md /usr/share/licenses/vaultwarden-export-rclone/

# Run unprivileged. The Bitwarden CLI keeps its session under $HOME/.config, so
# the user needs its own writable home; the fixed uid makes bind mounts predictable.
RUN addgroup -g 10001 app && \
    adduser -S -u 10001 -G app -h /home/app app
ENV HOME=/home/app
USER app

ENTRYPOINT ["/usr/local/bin/export-and-upload.sh"]
