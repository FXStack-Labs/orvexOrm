# scripts/luacheck/Dockerfile
# luacheck 1.2.0 (the CI version) on the Lua 5.4.9 image, pinned by digest, so the lint runs
# without a local Lua or luarocks. Built and run by scripts/luacheck.sh.
FROM nickblah/lua:5.4.9-luarocks@sha256:c9ccaeb9589bb0725f926713a1ad42ca2c877bfa6e1f0a1e6d7efc58d564640c

# luafilesystem, a luacheck dependency, is compiled: gcc is only needed during the install.
RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends gcc libc6-dev \
    && luarocks install luacheck 1.2.0-1 \
    && apt-get purge -y -qq gcc libc6-dev \
    && apt-get autoremove -y -qq \
    && rm -rf /var/lib/apt/lists/* \
    && luacheck --version

WORKDIR /app
ENTRYPOINT ["luacheck"]
CMD ["."]
