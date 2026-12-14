# scripts/luacheck/Dockerfile
# luacheck 1.2.0 (the CI version) on the Lua 5.4.9 image, pinned by digest, so the lint runs
# without a local Lua or luarocks. Built and run by scripts/luacheck.sh.
# Same install as .github/workflows/test.yml: the three rocks are downloaded, checked against
# rocks.sha256 (the hash list CI reads too), then installed from the local files only.
FROM nickblah/lua:5.4.9-luarocks@sha256:c9ccaeb9589bb0725f926713a1ad42ca2c877bfa6e1f0a1e6d7efc58d564640c

COPY rocks.sha256 /tmp/rocks/rocks.sha256

# luafilesystem, a luacheck dependency, is compiled: gcc and curl are only needed during the install.
RUN set -eu \
    && apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends gcc libc6-dev curl ca-certificates \
    && cd /tmp/rocks \
    && for rock in argparse-0.7.1-1 luafilesystem-1.8.0-1 luacheck-1.2.0-1; do \
         curl -sSfLO "https://luarocks.org/${rock}.src.rock"; \
       done \
    && sha256sum -c rocks.sha256 \
    && luarocks install --deps-mode=none ./argparse-0.7.1-1.src.rock \
    && luarocks install --deps-mode=none ./luafilesystem-1.8.0-1.src.rock \
    && luarocks install --deps-mode=none ./luacheck-1.2.0-1.src.rock \
    && cd / && rm -rf /tmp/rocks \
    && apt-get purge -y -qq gcc libc6-dev curl \
    && apt-get autoremove -y -qq \
    && rm -rf /var/lib/apt/lists/* \
    && luacheck --version

WORKDIR /app
# luacheck only reads the tree: never root, even when run without scripts/luacheck.sh
# (which maps the caller's uid:gid with --user anyway).
USER 65534:65534
ENTRYPOINT ["luacheck"]
CMD ["."]
