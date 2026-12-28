#!/usr/bin/env bash
# Offline production installer regression. Host tool stubs fail, while the
# fake Podman engine supplies a separate Linux tool directory to its commands.
set -euo pipefail
deploy=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/host" "$fixture/container" "$fixture/home"
export TEST_ROOT="$fixture"
TEST_HOST_PYTHON="$(command -v python3)"
export TEST_HOST_PYTHON
export TEST_SYSTEM_PATH="$PATH"

for name in python python3 python3.12 pip git uv brew; do
  cat >"$fixture/host/$name" <<'FORBIDDEN'
#!/bin/sh
echo "host tool invoked: $0" >> "$TEST_ROOT/forbidden"
exit 99
FORBIDDEN
  chmod +x "$fixture/host/$name"
done

cat >"$fixture/host/podman" <<'PODMAN'
#!/usr/bin/env bash
set -eu
case "$1" in
info)
  case "$*" in
    *RemoteSocket.Path*) echo /run/user/1000/podman/podman.sock ;;
    *Host.Security.Rootless*) echo true ;;
  esac
  ;;
image)
  case "$*" in
    *org.opencontainers.image.version*) image=${!#}; echo "${image##*:}" ;;
    *org.opencontainers.image.revision*) echo test-revision ;;
    *RepoDigests*) echo 'fixture@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' ;;
  esac
  ;;
run)
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --env) case "$2" in *=*) export "$2" ;; esac; shift 2 ;;
      --volume | --workdir | --security-opt | --user) shift 2 ;;
      --entrypoint) shift 3; break ;;
      *) shift ;;
    esac
  done
  echo 'container command' >> "$TEST_ROOT/engine"
  export PATH="$TEST_ROOT/container:$TEST_ROOT/host:$TEST_SYSTEM_PATH"
  exec /bin/bash "$@"
  ;;
container) exit 1 ;;
network) [ "${2:-}" = ls ] || exit 1 ;;
*) ;;
esac
PODMAN

cat >"$fixture/host/curl" <<'CURL'
#!/usr/bin/env bash
set -eu
output= url=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) output=$2; shift 2 ;;
    https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
file=${url##*%3A}
file=${file%%:download*}
case "$file" in
  *.sha256) /usr/bin/shasum -a 256 "$TEST_ROOT/payload" >"$output" ;;
  *) cp "$TEST_ROOT/payload" "$output" ;;
esac
CURL

cat >"$fixture/payload" <<'SDK'
#!/bin/sh
case "${1:-}" in
  prepare)
    if [ "${2:-}" = --help ]; then echo '--container-sdk'; exit 0; fi
    [ "${TEST_FAIL_PREPARE:-0}" != 1 ] || exit 41
    [ -f "$MN_HOME/runtime.token" ] || printf 'runtime-token\n' > "$MN_HOME/runtime.token"
    ;;
esac
SDK

cat >"$fixture/container/uname" <<'UNAME'
#!/bin/sh
case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; esac
UNAME

cat >"$fixture/container/python3" <<'PYTHON'
#!/usr/bin/env bash
set -eu
echo 'container Python' >> "$TEST_ROOT/engine"
case "${1:-} ${2:-}" in
  '-m venv') mkdir -p "$3/bin"; cp "$0" "$3/bin/python" ;;
  '-m pip')
    if [ "$3" = wheel ]; then
      destination= source=
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --wheel-dir) destination=$2; shift ;;
          *.whl*) source=${1%%\[*} ;;
        esac
        shift
      done
      mkdir -p "$destination"
      cp "$source" "$destination/"
    fi
    ;;
  '- '*) exec "$TEST_HOST_PYTHON" "$@" ;;
  *) ;;
esac
PYTHON

cat >"$fixture/container/tar" <<'TAR'
#!/bin/bash
while [ "$1" != -C ]; do shift; done
mkdir -p "$2"/{graphs,components,commands,agents}
printf '[]\n' >"$2/index.json"
TAR

cat >"$fixture/container/shasum" <<'SHASUM'
#!/bin/bash
case "${!#}" in
  */.wac.*) echo '7cd490edbd452221ef89e6750fc43eacc9b71b1242095eb577cb9a3bf0d3beda  fixture' ;;
  *) exec /usr/bin/shasum "$@" ;;
esac
SHASUM

chmod +x "$fixture/host/"* "$fixture/container/"* "$fixture/payload"
export HOME="$fixture/home" MN_HOME="$fixture/home/runtime" SHELL=/bin/sh
export PATH="$fixture/host:$TEST_SYSTEM_PATH"
export MN_INSTALL_VERBOSE=Y

install_runtime() {
  /bin/bash "$deploy/install.sh" --runtime-only --yes --no-start --no-redis --no-context-engine --no-openshell --verbose "$@" >"$fixture/install.log" 2>&1
}
MN_CONTEXT_HOST_PORT=50152 MN_ARTIFACT_PORT=55760 install_runtime || {
  cat "$fixture/install.log"
  exit 1
}

[ ! -e "$fixture/forbidden" ]
[ -L "$MN_HOME/venv" ]
[ -x "$MN_HOME/bin/mn-runtime-host" ]
[ -x "$MN_HOME/venv/bin/mn-native-sdk-grpc" ]
[ -x "$MN_HOME/venv/bin/wac" ]
[ -f "$MN_HOME/runtime.token" ]
grep -q '^MN_RUNTIME_SDK_IMAGE=' "$MN_HOME/docker-compose.env"
grep -q 'container Python' "$fixture/engine"
[ ! -e "$MN_HOME/python" ] && [ ! -e "$MN_HOME/uv" ]

# Reinstall replaces only the managed Linux environment, retaining state.
previous=$(readlink "$MN_HOME/venv")
printf 'durable job state\n' >"$MN_HOME/durable"
install_runtime || {
  cat "$fixture/install.log"
  exit 1
}
current=$(readlink "$MN_HOME/venv")
[ "$current" != "$previous" ]
[ ! -e "$MN_HOME/$previous" ]
[ "$(cat "$MN_HOME/durable")" = 'durable job state' ]
[ "$(cat "$MN_HOME/runtime.token")" = runtime-token ]
grep -qx 'MN_CONTEXT_HOST_PORT=50152' "$MN_HOME/docker-compose.env"
grep -qx 'MN_ARTIFACT_PORT=55760' "$MN_HOME/docker-compose.env"

# A failed replacement restores the prior generation and its host launcher.
if TEST_FAIL_PREPARE=1 install_runtime; then
  printf 'Expected runtime preparation to fail\n' >&2
  exit 1
fi
[ "$(readlink "$MN_HOME/venv")" = "$current" ]
[ -x "$MN_HOME/bin/mn-runtime" ]
[ -f "$MN_HOME/durable" ]

printf 'YES\n' | install_runtime --reset || {
  cat "$fixture/install.log"
  exit 1
}
[ ! -e "$MN_HOME/durable" ]
[ -L "$MN_HOME/venv" ]
/bin/bash "$deploy/uninstall.sh" --runtime-only --yes --verbose >"$fixture/uninstall.log" 2>&1 || {
  cat "$fixture/uninstall.log"
  exit 1
}
[ ! -e "$MN_HOME" ]
[ ! -e "$fixture/forbidden" ]

# All three roles use their normal entry point. The standalone client must
# also skip the container path entirely.
mkdir -p "$fixture/dist" "$fixture/webui"
printf 'browser fixture\n' >"$fixture/webui/index.html"
for name in mn mn-api mn-client-support; do
  printf '\000asm\015\000\001\000' >"$fixture/dist/$name.wasm"
  /usr/bin/shasum -a 256 "$fixture/dist/$name.wasm" >"$fixture/dist/$name.wasm.sha256"
done
case "$(uname -s)/$(uname -m)" in
Darwin/arm64) target=aarch64-apple-darwin ;;
Darwin/x86_64) target=x86_64-apple-darwin ;;
Linux/aarch64 | Linux/arm64) target=aarch64-unknown-linux-gnu ;;
Linux/x86_64) target=x86_64-unknown-linux-gnu ;;
*) exit 1 ;;
esac
cp "$fixture/payload" "$fixture/dist/mn-web-ui-server-$target"
/usr/bin/shasum -a 256 "$fixture/dist/mn-web-ui-server-$target" >"$fixture/dist/mn-web-ui-server-$target.sha256"
cat >"$fixture/wasmtime" <<'WASM'
#!/bin/sh
case "$1" in
  --version) echo 'wasmtime 51.0.0' ;;
  run) printf '#!/bin/sh\nexit 0\n' ;;
esac
WASM
chmod +x "$fixture/wasmtime"
export MN_CLIENT_DIST_DIR="$fixture/dist" MN_WASMTIME_BIN="$fixture/wasmtime"
MN_HOME="$fixture/home/full" MN_WEB_UI_DIST_DIR="$fixture/webui" \
  /bin/bash "$deploy/install.sh" --yes --no-start --no-redis --no-context-engine --no-openshell --verbose >"$fixture/full.log" 2>&1 || {
  cat "$fixture/full.log"
  exit 1
}
[ -x "$fixture/home/full/bin/mn" ]
[ -x "$fixture/home/full/bin/mn-runtime" ]
[ -f "$fixture/home/full/webui/index.html" ]
count=$(wc -l <"$fixture/engine")
MN_HOME="$fixture/home/client" /bin/bash "$deploy/install.sh" --no-runtime --yes >"$fixture/client.log" 2>&1 || {
  cat "$fixture/client.log"
  exit 1
}
[ -x "$fixture/home/client/bin/mn" ]
[ ! -e "$fixture/home/client/venv" ]
[ "$(wc -l <"$fixture/engine")" = "$count" ]
[ ! -e "$fixture/forbidden" ]
printf 'production container install test passed\n'
