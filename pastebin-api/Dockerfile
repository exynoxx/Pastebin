# Cross-compile without QEMU: Nim->C natively on $BUILDPLATFORM, then zig cc to the target.
# Target glibc, NOT musl: libsqlite3/openssl are dlopen'd at runtime and zig's musl output has no
# dynamic loader. Build context is the REPO ROOT (webframework/ and common/ must be copied in).
ARG ZIG_VERSION=0.13.0
# Low enough to run on the runtime image's glibc (bookworm = 2.36).
ARG GLIBC_VERSION=2.31

FROM --platform=$BUILDPLATFORM nimlang/nim:2.2.4-alpine AS build
ARG TARGETARCH
ARG ZIG_VERSION
ARG GLIBC_VERSION
WORKDIR /src

RUN apk add --no-cache curl xz && \
    curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/zig-linux-x86_64-${ZIG_VERSION}.tar.xz" \
      | tar -xJ -C /opt && \
    ln -s "/opt/zig-linux-x86_64-${ZIG_VERSION}/zig" /usr/local/bin/zig

COPY pastebin-api/pastebin.nimble pastebin-api/nim.cfg ./
RUN nimble install -dy

COPY webframework /webframework
COPY common /common
COPY pastebin-api/src ./src

RUN set -eux; \
    case "$TARGETARCH" in \
      arm64) ZTARGET="aarch64-linux-gnu.${GLIBC_VERSION}"; NIMCPU=arm64 ;; \
      amd64) ZTARGET="x86_64-linux-gnu.${GLIBC_VERSION}";  NIMCPU=amd64 ;; \
      *) echo "unsupported TARGETARCH=$TARGETARCH" >&2; exit 1 ;; \
    esac; \
    printf '#!/bin/sh\nexec zig cc -target %s "$@"\n'  "$ZTARGET" > /usr/local/bin/zcc; \
    printf '#!/bin/sh\nexec zig c++ -target %s "$@"\n' "$ZTARGET" > /usr/local/bin/zcxx; \
    chmod +x /usr/local/bin/zcc /usr/local/bin/zcxx; \
    nim c -d:release \
      --os:linux --cpu:$NIMCPU \
      --cc:clang --clang.exe:zcc --clang.linkerexe:zcc --clang.cpp.exe:zcxx --clang.cpp.linkerexe:zcxx \
      --passC:-fPIC \
      -o:/out/pastebin src/main.nim

FROM debian:bookworm-slim AS final
RUN apt-get update && \
    apt-get install -y --no-install-recommends libsqlite3-0 openssl ca-certificates && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /data/blobs /data/db /data/logs && \
    groupadd -g 1654 app && useradd -u 1654 -g 1654 -M -N app && \
    chown -R 1654:1654 /data
COPY --from=build /out/pastebin /usr/local/bin/pastebin
USER 1654:1654
WORKDIR /data
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/pastebin"]
