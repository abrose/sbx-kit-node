# syntax=docker/dockerfile:1
# The base image has no mount command. A static busybox does the bind mounts for sbx-node-modules; it stays out of
# the PATH.
FROM debian:trixie-slim AS build
RUN apt-get update \
    && apt-get install -y --no-install-recommends busybox-static \
    && rm -rf /var/lib/apt/lists/*
# The folders land over /usr of the sandbox: a fixed mode keeps the umask of the checkout out of them.
COPY --chmod=0755 files/ /out/
RUN install -D -m 0755 "$(command -v busybox)" /out/usr/local/lib/sbx-node/busybox
# The Yarn config of the agent user: a plain file of agent's own.
RUN chmod 0644 /out/home/agent/.yarnrc.yml && chown -R 1000:1000 /out/home/agent

FROM scratch
COPY --from=build /out /
