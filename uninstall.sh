#!/usr/bin/env bash
set +vx
set -e
if ! command -v podman >/dev/null 2>&1 && [ -d /opt/podman/bin ]; then export PATH="/opt/podman/bin:$PATH"; fi

# Keep uninstaller output visible even when prompts are piped.
exec 3>&1

if [ -t 3 ] && [ -z "${NO_COLOR+x}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
  ESC="$(printf '\033')"
  BOLD="${ESC}[1m"
  RED="${ESC}[31m"
  GREEN="${ESC}[32m"
  YELLOW="${ESC}[33m"
  BLUE="${ESC}[34m"
  CYAN="${ESC}[36m"
  RESET="${ESC}[0m"
else
  BOLD=""
  RED=""
  GREEN=""
  YELLOW=""
  BLUE=""
  CYAN=""
  RESET=""
fi

function print_header() {
  printf '\n%s%s%s\n' "${RED}${BOLD}" "MirrorNeuron Uninstaller" "$RESET" >&3
}

function print_step() {
  MN_UNINSTALL_STEP="$1"
  printf '%s==>%s %s\n' "${CYAN}${BOLD}" "$RESET" "$1" >&3
}
function print_success() { printf '%s✓%s %s\n' "${GREEN}${BOLD}" "$RESET" "$1" >&3; }
function print_warning() { printf '%swarning:%s %s\n' "${YELLOW}${BOLD}" "$RESET" "$1" >&3; }
function print_error() { printf '%serror:%s %s\n' "${RED}${BOLD}" "$RESET" "$1" >&3; }

ASSUME_YES="N"
CLIENT_ONLY="N"
RUNTIME_ONLY="N"
MN_UNINSTALL_VERBOSE="N"
MN_UNINSTALL_LOG=""
MN_UNINSTALL_STEP="Checking installation"

# All user-facing messages use fd 3. Keep tool output private by default,
# including scripts printed by child commands, and retain diagnostics on failure.
function finish_uninstall() {
  local status="$1"
  trap - EXIT
  if [ "$status" -ne 0 ]; then
    print_error "Uninstallation failed during: $MN_UNINSTALL_STEP."
    if [ -n "$MN_UNINSTALL_LOG" ]; then
      printf 'Next: review diagnostics at %s, resolve the error, then retry.\n' "$MN_UNINSTALL_LOG" >&3
    else
      printf 'Next: resolve the error above, then retry.\n' >&3
    fi
  elif [ -n "$MN_UNINSTALL_LOG" ]; then
    rm -f -- "$MN_UNINSTALL_LOG" || true
  fi
  exit "$status"
}

function start_uninstall_output() {
  if [ "$MN_UNINSTALL_VERBOSE" != "Y" ]; then
    if ! MN_UNINSTALL_LOG="$(
      umask 077
      mktemp "${TMPDIR:-/tmp}/mn-uninstall.XXXXXXXX"
    )"; then
      print_error "Could not create a diagnostic log. Check TMPDIR and retry."
      exit 1
    fi
    exec >"$MN_UNINSTALL_LOG" 2>&1
  fi
  trap 'finish_uninstall "$?"' EXIT
}

function usage() {
  cat >&3 <<EOF
Usage: ./uninstall.sh [options]

Options:
  --yes, -y   Run non-interactively and answer yes to prompts.
  --runtime-only Remove the runtime install (default ~/.mn-runtime).
  --no-runtime Remove the client install (default ~/.mn), without runtime cleanup.
  -v, --verbose Show diagnostic command output.
  MN_HOME=/path Override the runtime state directory. Defaults to ${HOME}/.mn.
  -h, --help  Show this help.
EOF
}

for arg in "$@"; do
  case "$arg" in
  --yes | -y) ASSUME_YES="Y" ;;
  --no-runtime) CLIENT_ONLY="Y" ;;
  --runtime-only) RUNTIME_ONLY="Y" ;;
  -v | --verbose) MN_UNINSTALL_VERBOSE="Y" ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    print_warning "Unknown option: $arg"
    usage
    exit 1
    ;;
  esac
done

function ask() {
  local prompt="$1"
  local default="$2"
  local answer

  if [ "$ASSUME_YES" = "Y" ]; then
    echo "Y"
    return
  fi

  if [ "$default" = "Y" ]; then
    prompt="${prompt} [Y/n]: "
  elif [ "$default" = "N" ]; then
    prompt="${prompt} [y/N]: "
  else
    prompt="${prompt} [${default}]: "
  fi

  echo -ne "${BLUE}${BOLD}?${RESET} ${prompt}" >&3

  if [ -c /dev/tty ]; then
    read -r answer </dev/tty
  else
    read -r answer
  fi

  if [ -z "$answer" ]; then
    answer="$default"
  fi

  answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')
  case "$answer" in
  y | yes) echo "Y" ;;
  n | no) echo "N" ;;
  *) echo "$answer" ;;
  esac
}

if [ "$CLIENT_ONLY" = "Y" ] && [ "$RUNTIME_ONLY" = "Y" ]; then
  print_error "--no-runtime and --runtime-only cannot be combined."
  exit 1
fi
print_header

print_warning "This permanently removes MirrorNeuron components and configuration."
CONFIRM=$(ask "Are you sure you want to proceed?" "N")

if [ "$CONFIRM" != "Y" ]; then
  print_warning "Uninstallation aborted."
  exit 0
fi

start_uninstall_output

INSTALL_DIR="${MN_HOME:-${HOME}/.mn}"
if [ "$CLIENT_ONLY" = "Y" ]; then
  INSTALL_DIR="${MN_HOME:-${HOME}/.mn}"
elif [ "$RUNTIME_ONLY" = "Y" ]; then
  INSTALL_DIR="${MN_HOME:-${HOME}/.mn-runtime}"
  if [ ! -f "$INSTALL_DIR/install_metadata.json" ] || ! grep -Eq '"install_role"[[:space:]]*:[[:space:]]*"runtime"' "$INSTALL_DIR/install_metadata.json"; then
    print_error "MN_HOME is not a runtime-only installation."
    exit 1
  fi
fi
if [ "$CLIENT_ONLY" = "Y" ] || { [ -f "$INSTALL_DIR/install_metadata.json" ] && grep -Eq '"install_role"[[:space:]]*:[[:space:]]*"client"' "$INSTALL_DIR/install_metadata.json"; }; then
  if [ -L "$INSTALL_DIR" ] || [ -L "$INSTALL_DIR/bin" ] || [ ! -f "$INSTALL_DIR/install_metadata.json" ] ||
    ! grep -Eq '"install_role"[[:space:]]*:[[:space:]]*"client"' "$INSTALL_DIR/install_metadata.json" ||
    [ -e "$INSTALL_DIR/docker-compose.yml" ] || [ -e "$INSTALL_DIR/docker-compose.env" ]; then
    print_error "MN_HOME is not a client installation. Refusing runtime cleanup."
    exit 1
  fi
  INSTALL_DIR="$(cd "$INSTALL_DIR" && pwd -P)"
  if [ "$INSTALL_DIR" = / ] || [ "$INSTALL_DIR" = "$(cd "$HOME" && pwd -P)" ] || [ "$INSTALL_DIR" = "$(pwd -P)" ]; then
    print_error "Refusing to remove a protected directory."
    exit 1
  fi
  print_step "Removing client packages, connection and downloaded results"
  rm -rf "$INSTALL_DIR/venv" "$INSTALL_DIR/python" "$INSTALL_DIR/uv" "$INSTALL_DIR/tmp" "$INSTALL_DIR/cache" "$INSTALL_DIR/logs" "$INSTALL_DIR/outputs"
  rm -rf "$INSTALL_DIR/client-releases"
  rm -f "$INSTALL_DIR/client-current" "$INSTALL_DIR/mn" "$INSTALL_DIR/bin/mn-client-support" "$INSTALL_DIR/bin/mn-web-ui-server"
  rm -f "$INSTALL_DIR/bin/mn" "$INSTALL_DIR/bin/mn-api" "$INSTALL_DIR/client.json" "$INSTALL_DIR/.client.lock" "$INSTALL_DIR/api.token" "$INSTALL_DIR/install_metadata.json" "$INSTALL_DIR/env" "$INSTALL_DIR/env.fish"
  rmdir "$INSTALL_DIR/bin" 2>/dev/null || true
  rmdir "$INSTALL_DIR" 2>/dev/null || true
  print_success "MirrorNeuron client removed."
  exit 0
fi
UI_DIR="${INSTALL_DIR}/webui"
BIN_DIR="${HOME}/.local/bin"
RUNTIME_BIN_DIR="${INSTALL_DIR}/bin"
VENV_DIR="${INSTALL_DIR}/venv"

RUNTIME_COMPOSE_FILE="${INSTALL_DIR}/docker-compose.yml"
RUNTIME_COMPOSE_ENV="${INSTALL_DIR}/docker-compose.env"
PODMAN_CLEANUP_MACHINE=""
CONTAINER_SDK=N
if [ -f "$RUNTIME_COMPOSE_ENV" ] && grep -q '^MN_RUNTIME_SDK_IMAGE=.' "$RUNTIME_COMPOSE_ENV"; then
  CONTAINER_SDK=Y
fi

# Cancelling a start leaves sandbox processes that systemd kills after 90 seconds, and Podman then
# cannot stop their container. So let a start that is in progress finish first.
function wait_for_boot_service() {
  local home unit
  home="$(cd "$INSTALL_DIR" 2>/dev/null && pwd -P)" || return 0
  unit="$(printf '%s' "$home" | sha256sum)" || return 0
  unit="mirror-neuron-runtime-${unit:0:16}.service"
  [ -n "$(systemctl --user show -p Job --value "$unit" 2>/dev/null)" ] || return 0
  print_step "Waiting for the runtime to finish starting"
  # This joins the start in progress. If that fails, the removal goes on as before.
  systemctl --user start --job-mode=fail "$unit" || true
}

if [ "$CONTAINER_SDK" = Y ] && [ "$(uname -s)" = Linux ]; then
  wait_for_boot_service
  print_step "Removing runtime boot service"
  MN_HOME="$INSTALL_DIR" "$RUNTIME_BIN_DIR/mn-runtime" boot-service --remove
elif [ "$(uname -s)" = Linux ] && [ -x "$VENV_DIR/bin/python" ] &&
  "$VENV_DIR/bin/python" -c 'from mn_sdk.host import boot_service' >/dev/null 2>&1; then
  wait_for_boot_service
  print_step "Removing runtime boot service"
  "$VENV_DIR/bin/python" -m mn_sdk.host.boot_service --remove "$INSTALL_DIR"
fi </dev/null

function read_env_value() {
  local file="$1"
  local key="$2"
  [ -f "$file" ] || return 0
  awk -F= -v key="$key" '$1 == key {print substr($0, index($0, "=") + 1); exit}' "$file"
}

COMPOSE_PROJECT_NAME="$(read_env_value "$RUNTIME_COMPOSE_ENV" "COMPOSE_PROJECT_NAME")"
COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-mirror-neuron}"
WORKER_COMPOSE_PROJECT_NAME="$(read_env_value "$RUNTIME_COMPOSE_ENV" "MN_DOCKER_WORKER_COMPOSE_PROJECT")"
WORKER_COMPOSE_PROJECT_NAME="${WORKER_COMPOSE_PROJECT_NAME:-${MN_DOCKER_WORKER_COMPOSE_PROJECT:-mirror-neuron-workers}}"
DOCKER_NETWORK_NAME="$(read_env_value "$RUNTIME_COMPOSE_ENV" "MN_DOCKER_NETWORK_NAME")"
DOCKER_NETWORK_NAME="${DOCKER_NETWORK_NAME:-mirror-neuron-runtime}"
DOCKER_NETWORK_EXTERNAL_VALUE="$(read_env_value "$RUNTIME_COMPOSE_ENV" "MN_DOCKER_NETWORK_EXTERNAL")"
DOCKER_NETWORK_EXTERNAL_KNOWN="N"
if [ -n "$DOCKER_NETWORK_EXTERNAL_VALUE" ]; then
  DOCKER_NETWORK_EXTERNAL_KNOWN="Y"
fi
case "$(printf '%s' "$DOCKER_NETWORK_EXTERNAL_VALUE" | tr '[:upper:]' '[:lower:]')" in
1 | true | yes | y) DOCKER_NETWORK_EXTERNAL="Y" ;;
*) DOCKER_NETWORK_EXTERNAL="N" ;;
esac

function runtime_compose_down() {
  if [ "$CONTAINER_SDK" = Y ]; then
    MN_HOME="$INSTALL_DIR" "$RUNTIME_BIN_DIR/mn-runtime" compose -- down --remove-orphans --volumes --rmi local
    return
  fi
  local -a args=(--project-name "$COMPOSE_PROJECT_NAME" -f "$RUNTIME_COMPOSE_FILE")
  if [ -f "$RUNTIME_COMPOSE_ENV" ]; then
    args+=(--env-file "$RUNTIME_COMPOSE_ENV")
  fi
  "$VENV_DIR/bin/python" -m mn_sdk.containers.podman_compose "${args[@]}" down --remove-orphans --volumes --rmi local
}

# Remove an installation's microservices, Docker workers and OpenShell gateway.
# OpenShell labels each worker with a path in the gateway's state.
function remove_sandbox_containers() {
  local home listed container sandbox source owner sandboxes=()
  home="$(cd "$1" 2>/dev/null && pwd -P)" || return 0
  listed="$(podman ps -aq --filter "label=mirror-neuron.home=$home" --filter label=mirror-neuron.resource-kind=microservice)" || return 1
  while IFS= read -r container; do
    [ -z "$container" ] || podman rm -f "$container" >/dev/null || return 1
  done <<<"$listed"
  listed="$(podman ps -aq --filter label=openshell.managed=true --format \
    '{{.ID}} {{index .Labels "openshell.ai/sandbox-id"}} {{index .Labels "openshell.ai/runtime-binary-source"}}')" || return 1
  while IFS=' ' read -r container sandbox source; do
    owner="$(cd "${source%%/openshell-state/*}" 2>/dev/null && pwd -P)" || continue
    [ "$owner" = "$home" ] || continue
    podman rm -f "$container" >/dev/null || return 1
    sandboxes+=("$sandbox")
  done <<<"$listed"
  if [ "${#sandboxes[@]}" -gt 0 ]; then
    for sandbox in "${sandboxes[@]}"; do
      podman volume rm -f "openshell-channel-$sandbox" "openshell-control-$sandbox" >/dev/null 2>&1 || true
      podman secret rm "openshell-token-$sandbox" "openshell-tls-ca-$sandbox" "openshell-resolver-$sandbox" >/dev/null 2>&1 || true
    done
  fi
  listed="$(podman container inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' mirror-neuron-openshell 2>/dev/null)" || return 0
  while IFS= read -r source; do
    case "$source" in */openshell-state/*) ;; *) continue ;; esac
    owner="$(cd "${source%%/openshell-state/*}" 2>/dev/null && pwd -P)" || continue
    if [ "$owner" = "$home" ]; then
      podman rm -f mirror-neuron-openshell >/dev/null || return 1
      break
    fi
  done <<<"$listed"
}

function remove_compose_project_resources() {
  local resource_id
  local resource_name
  local network_project
  local cleanup_failed="N"

  local project_name
  local resources
  local projects=("$COMPOSE_PROJECT_NAME")
  if [ "$WORKER_COMPOSE_PROJECT_NAME" != "$COMPOSE_PROJECT_NAME" ]; then
    projects+=("$WORKER_COMPOSE_PROJECT_NAME")
  fi

  # Workers use a separate SDK Compose project and attach to the runtime
  # network. Remove every project's containers before shared dependencies.
  for project_name in "${projects[@]}"; do
    if ! resources=$(podman ps -aq --filter "label=com.docker.compose.project=${project_name}" 2>/dev/null); then
      print_error "Could not list containers for Compose project $project_name."
      return 1
    fi
    while IFS= read -r resource_id; do
      [ -n "$resource_id" ] || continue
      if ! podman rm -f "$resource_id" >/dev/null 2>&1; then
        print_error "Could not remove container $resource_id (project $project_name)."
        cleanup_failed="Y"
      fi
    done <<<"$resources"
  done
  [ "$cleanup_failed" = "N" ] || return 1

  for project_name in "${projects[@]}"; do
    if ! resources=$(podman volume ls -q --filter "label=com.docker.compose.project=${project_name}" 2>/dev/null); then
      print_error "Could not list volumes for Compose project $project_name."
      return 1
    fi
    while IFS= read -r resource_id; do
      [ -n "$resource_id" ] || continue
      if ! podman volume rm -f "$resource_id" >/dev/null 2>&1; then
        print_error "Could not remove volume $resource_id (project $project_name)."
        cleanup_failed="Y"
      fi
    done <<<"$resources"

    if ! resources=$(podman network ls \
      --filter "label=com.docker.compose.project=${project_name}" \
      --format '{{.ID}} {{.Name}}' 2>/dev/null); then
      print_error "Could not list networks for Compose project $project_name."
      return 1
    fi
    while IFS=' ' read -r resource_id resource_name; do
      [ -n "$resource_id" ] || continue
      if [ "$DOCKER_NETWORK_EXTERNAL" = "Y" ] &&
        [ "$resource_name" = "$DOCKER_NETWORK_NAME" ]; then
        continue
      fi
      if ! podman network rm "$resource_id" >/dev/null 2>&1; then
        print_error "Could not remove network $resource_name ($resource_id); check its attached containers."
        cleanup_failed="Y"
      fi
    done <<<"$resources"
  done

  if [ "$DOCKER_NETWORK_EXTERNAL" != "Y" ] &&
    podman network inspect "$DOCKER_NETWORK_NAME" >/dev/null 2>&1; then
    network_project="$(podman network inspect -f '{{ index .Labels "com.docker.compose.project" }}' "$DOCKER_NETWORK_NAME" 2>/dev/null || true)"
    if [ "$network_project" = "$COMPOSE_PROJECT_NAME" ] ||
      [ "$DOCKER_NETWORK_EXTERNAL_KNOWN" = "Y" ]; then
      if ! podman network rm "$DOCKER_NETWORK_NAME" >/dev/null 2>&1; then
        print_error "Could not remove network $DOCKER_NETWORK_NAME; check its attached containers."
        cleanup_failed="Y"
      fi
    fi
  fi

  [ "$cleanup_failed" = "N" ]
}

# Keep these machine helpers in sync with install.sh, which ships separately.
function mn_podman_with_timeout() (
  local limit="$1" command_pid="" timer_pid="" status=0
  shift
  mn_podman_deadline="$(mktemp -d "${TMPDIR:-/tmp}/mn-podman-timeout.XXXXXXXX")" || return 1
  trap '[ -z "$command_pid" ] || kill -TERM "$command_pid" 2>/dev/null || true
        [ -z "$timer_pid" ] || { kill -TERM "$timer_pid" 2>/dev/null || true; wait "$timer_pid" 2>/dev/null || true; }
        rm -rf -- "$mn_podman_deadline"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  podman "$@" </dev/null &
  command_pid=$!
  (
    # Background sleep lets the shell handle cancellation immediately. Close
    # the UI descriptor too, so no timer holds a caller's captured output open.
    sleeper=""
    trap '[ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null || true' EXIT
    trap 'exit 0' INT TERM
    sleep "$limit" &
    sleeper=$!
    wait "$sleeper" || exit 0
    : >"$mn_podman_deadline/expired"
    kill -TERM "$command_pid" 2>/dev/null || exit 0
    sleep 1 &
    sleeper=$!
    wait "$sleeper" || exit 0
    kill -KILL "$command_pid" 2>/dev/null || true
  ) </dev/null >/dev/null 2>&1 3>&- &
  timer_pid=$!
  wait "$command_pid" || status=$?
  command_pid=""
  kill -TERM "$timer_pid" 2>/dev/null || true
  wait "$timer_pid" 2>/dev/null || true
  timer_pid=""
  if [ -f "$mn_podman_deadline/expired" ]; then
    printf 'Podman command timed out after %ss: podman %s\n' "$limit" "$*" >&2
    return 124
  fi
  return "$status"
)

function mn_podman_query() { mn_podman_with_timeout 5 "$@"; }

function mn_podman_connection_machine() {
  local connections
  connections="$(mn_podman_query system connection list --format '{{.Default}} {{.IsMachine}} {{.Name}} {{.URI}}')" || return 1
  awk -v selected="${CONTAINER_CONNECTION:-}" '
    (selected == "" ? $1 == "true" : $3 == selected) {
      if ($2 != "true") exit 1
      if ($4 ~ /^ssh:\/\/root@/) sub(/-root$/, "", $3)
      print $3
      found = 1
      exit
    }
    END { if (selected != "" && !found) exit 1 }
  ' <<<"$connections"
}

function mn_boot_podman_machine() {
  local machine="$1" output status
  printf '==> Starting Podman machine %s (up to 120s)\n' "$machine" >&3
  # Detach stdin so Podman cannot prompt to change the default connection.
  if output="$(mn_podman_with_timeout 120 machine start "$machine" 2>&1)"; then
    if [ "$MN_UNINSTALL_VERBOSE" = Y ]; then printf '%s\n' "$output"; fi
    return 0
  else
    status=$?
  fi

  # Another process may have started the machine after the first inspect.
  # A timed-out start can report running even if Linux entered emergency mode.
  if [ "$status" -ne 124 ]; then
    case "$(mn_podman_query machine inspect --format '{{.State}}' "$machine" 2>/dev/null)" in
    running | starting) return 0 ;;
    esac
  fi
  printf '%s\n' "$output" >&2
  print_error "Could not start Podman machine $machine. Check the Podman output and retry."
  printf 'Next: inspect the Podman VM console log for boot errors. Repair the VM before retrying; do not remove it if its images or volumes must be preserved.\n' >&3
  return 1
}

function mn_wait_for_podman_api() {
  local attempt status
  # The VM can be running before its API is reachable.
  for attempt in {1..11}; do
    if mn_podman_query info >/dev/null 2>&1; then return 0; else status=$?; fi
    [ "$status" -ne 124 ] || return 1
    if [ "$attempt" -lt 11 ]; then sleep 1; fi
  done
  return 1
}

function mn_start_podman_machine() {
  local machine="$1" state info_error=""
  if ! state="$(mn_podman_query machine inspect --format '{{.State}}' "$machine")"; then
    print_error "Could not inspect Podman machine $machine. Check podman machine list."
    return 1
  fi
  case "$state" in
  stopped) mn_boot_podman_machine "$machine" || return 1 ;;
  running | starting) ;;
  *)
    print_error "Podman machine $machine is in state '$state'. Check podman machine list."
    return 1
    ;;
  esac

  if mn_wait_for_podman_api; then return 0; fi
  # Check the current connection and state again in case another process
  # changed the target or the machine is still booting.
  if [ "$(mn_podman_connection_machine)" = "$machine" ] &&
    [ "$(mn_podman_query machine inspect --format '{{.State}}' "$machine")" = running ]; then
    if info_error="$(LC_ALL=C mn_podman_query info 2>&1 >/dev/null)"; then return 0; fi
    case "$info_error" in
    *"connect: connection refused"* | *"target machine actively refused it"*)
      print_warning "Restarting Podman machine $machine once after its API refused connections. This interrupts its containers."
      if ! mn_podman_with_timeout 60 machine stop "$machine" >/dev/null; then
        print_error "Could not stop Podman machine $machine. Check the Podman output and retry."
        return 1
      fi
      mn_boot_podman_machine "$machine" || return 1
      if mn_wait_for_podman_api; then return 0; fi
      ;;
    esac
  fi

  print_error "Podman machine $machine is still unreachable."
  [ -z "$info_error" ] || printf '%s\n' "$info_error" >&2
  printf 'Next: check podman info and podman machine inspect %q, then retry.\n' "$machine" >&3
  return 1
}

function mn_ensure_podman_for_uninstall() {
  local machine
  if mn_podman_query info >/dev/null 2>&1; then return 0; fi
  case "$(uname -s)" in
  Darwin | MINGW* | MSYS* | CYGWIN*)
    if [ -n "${CONTAINER_HOST:-}" ] || ! machine="$(mn_podman_connection_machine)"; then
      print_error "The selected Podman connection is unreachable. Check it with podman info."
      return 1
    fi
    if [ -z "$machine" ]; then
      print_error "No Podman machine connection is selected. Check podman system connection list."
      return 1
    fi
    mn_start_podman_machine "$machine"
    ;;
  *)
    print_error "Podman is unavailable. Check podman info."
    return 1
    ;;
  esac
}

function mn_stop_empty_podman_machine() {
  local machine="$1" guest_user containers
  if [ "$(mn_podman_connection_machine 2>/dev/null)" != "$machine" ]; then
    print_warning "Could not confirm the connection to Podman machine $machine. Check its workloads before stopping it."
    return 0
  fi

  # Rootful connections can hide rootless workloads. Query both stores in the
  # VM, including any build containers kept outside Podman's container list.
  if ! guest_user="$(podman machine inspect --format '{{.SSHConfig.RemoteUsername}}' "$machine")" ||
    [ -z "$guest_user" ] || [ "$guest_user" = root ] ||
    ! containers="$(podman machine ssh --username "$guest_user" "$machine" \
      'podman --remote=false ps -aq --external && sudo -n podman --remote=false ps -aq --external' </dev/null)"; then
    print_warning "Could not check both container stores on Podman machine $machine. Check its workloads before stopping it."
    return 0
  fi
  if [ -n "$containers" ]; then
    print_step "Podman machine $machine has remaining containers."
    return 0
  fi

  print_step "Stopping empty Podman machine $machine"
  if podman machine stop "$machine" </dev/null >/dev/null; then
    print_success "Stopped Podman machine $machine."
  else
    print_warning "Could not stop Podman machine $machine."
    printf 'Next: retry podman machine stop %q\n' "$machine" >&3
  fi
}

function remove_docker_runtime_project() {
  local cleanup_failed="N"

  print_step "Checking Podman runtime"
  mn_ensure_podman_for_uninstall || return 1
  if [ "$CONTAINER_SDK" = Y ]; then
    if compgen -G "$INSTALL_DIR/models/llama.cpp/*/server.json" >/dev/null &&
      [ "$(podman container inspect --format '{{.State.Running}}' mirror-neuron-native-sdk-grpc 2>/dev/null || true)" = true ]; then
      MN_HOME="$INSTALL_DIR" "$RUNTIME_BIN_DIR/mn-runtime-python" -m mn_sdk.models.native_llama stop-all || return 1
    fi
    MN_HOME="$INSTALL_DIR" "$RUNTIME_BIN_DIR/mn-runtime" stop || return 1
  fi
  if [ "$(uname -s)" = Darwin ] && [ -z "${CONTAINER_HOST:-}" ]; then
    PODMAN_CLEANUP_MACHINE="$(mn_podman_connection_machine 2>/dev/null)" || PODMAN_CLEANUP_MACHINE=""
  fi

  # Model servers share the runtime network, but have independent lifecycles.
  print_step "Removing model containers and volumes"
  local model_filter="label=io.mirrorneuron.model.home=$INSTALL_DIR" model_resources resource
  model_resources="$(podman ps -aq --filter "$model_filter")" || return 1
  while IFS= read -r resource; do
    [ -z "$resource" ] || podman rm -f "$resource" || return 1
  done <<<"$model_resources"
  model_resources="$(podman volume ls -q --filter "$model_filter")" || return 1
  while IFS= read -r resource; do
    [ -z "$resource" ] || podman volume rm "$resource" || return 1
  done <<<"$model_resources"

  print_step "Removing Docker workers, their OpenShell gateway and microservices"
  if ! remove_sandbox_containers "$INSTALL_DIR"; then
    print_error "The Docker workers, their OpenShell gateway or microservices could not be removed."
    return 1
  fi

  print_step "Removing complete Compose project"
  if [ -f "$RUNTIME_COMPOSE_FILE" ]; then
    if ! runtime_compose_down >/dev/null 2>&1; then
      print_warning "Compose teardown was incomplete; cleaning resources by project label."
    fi
  else
    print_warning "Installed Compose file not found; cleaning resources by project label."
  fi

  if ! remove_compose_project_resources; then
    cleanup_failed="Y"
  fi
  if [ "$cleanup_failed" = "Y" ]; then
    print_error "Some MirrorNeuron Podman resources could not be removed."
    printf 'Next: resolve active Podman attachments, then rerun ./uninstall.sh --yes\n' >&3
    return 1
  fi

  print_success "Removed Compose containers, orphan services, named volumes, and owned networks."
}

# With `curl ... | bash`, this script is the standard input. Bash must read the rest of
# it first, and no command here may take it, or the removal stops early without an error.
{
  if command -v podman >/dev/null 2>&1; then
    if ! remove_docker_runtime_project; then
      exit 1
    fi
  else
    print_warning "Podman not installed, skipping container, volume, and network cleanup."
  fi

  if [ "$CONTAINER_SDK" != Y ] && compgen -G "$INSTALL_DIR/models/llama.cpp/*/server.json" >/dev/null; then
    print_step "Stopping native llama.cpp model servers"
    if ! MN_HOME="$INSTALL_DIR" "$VENV_DIR/bin/python" -m mn_sdk.models.native_llama stop-all; then
      print_error "Could not verify or stop the native model servers in $INSTALL_DIR."
      exit 1
    fi
  fi

  print_step "Removing Symlinks"
  rm -f "$BIN_DIR/mn" "$BIN_DIR/mn-api" "$RUNTIME_BIN_DIR/mn" "$RUNTIME_BIN_DIR/mn-api"
  print_success "Removed mn and mn-api command links."

  print_step "Removing Python Virtual Environment"
  if [ -d "$VENV_DIR" ]; then
    rm -rf "$VENV_DIR"
    print_success "Removed virtual environment at $VENV_DIR"
  else
    print_success "Virtual environment not found, skipping."
  fi

  print_step "Removing Core Installation"
  if [ -d "$INSTALL_DIR" ]; then
    rm -rf "$INSTALL_DIR"
    print_success "Removed core installation at $INSTALL_DIR"
  else
    print_success "Core installation not found, skipping."
  fi
  print_step "Removing Web UI Installation"
  if [ -d "$UI_DIR" ] || [ -L "$UI_DIR" ]; then
    rm -rf "$UI_DIR"
    print_success "Removed Web UI installation at $UI_DIR"
  else
    print_success "Web UI installation not found, skipping."
  fi
  print_step "Removing Podman Images and OpenShell Artifacts"
  if command -v podman &>/dev/null; then
    if podman image inspect mirror-neuron-core:latest >/dev/null 2>&1; then
      podman rmi mirror-neuron-core:latest >/dev/null 2>&1 || true
      print_success "Removed Core image."
    else
      print_success "Core image not found, skipping."
    fi

    if podman ps -a --format '{{.Names}}' | grep -q '^openshell-cluster-openshell$'; then
      podman rm -f openshell-cluster-openshell >/dev/null 2>&1 || true
      print_success "Removed OpenShell gateway container."
    else
      print_success "OpenShell gateway container not found, skipping."
    fi

    removed_image="N"
    for image in \
      $(podman image ls --format '{{.ID}}' --filter reference='localhost/mirror-neuron/worker' 2>/dev/null) \
      $(podman image ls --format '{{.ID}}' --filter reference='quay.io/ai-openshell/*' 2>/dev/null) \
      "ghcr.io/nvidia/openshell/gateway:latest" \
      "ghcr.io/nvidia/openshell/gateway:0.0.47" \
      "ghcr.io/nvidia/openshell/cluster:0.0.16" \
      "ghcr.io/nvidia/openshell/cluster:latest"; do
      if podman image inspect "$image" >/dev/null 2>&1; then
        podman rmi "$image" >/dev/null 2>&1 || true
        removed_image="Y"
      fi
    done

    if [ "$removed_image" = "Y" ]; then
      print_success "Removed OpenShell Podman image(s)."
    else
      print_success "OpenShell Podman images not found, skipping."
    fi

    OPENSHELL_CONTAINER_CONFIG_DIR="${OPENSHELL_CONTAINER_CONFIG_DIR:-$HOME/.config/openshell-mirror-neuron}"
    if [ -d "$OPENSHELL_CONTAINER_CONFIG_DIR" ]; then
      rm -rf "$OPENSHELL_CONTAINER_CONFIG_DIR"
      print_success "Removed MirrorNeuron OpenShell container config at $OPENSHELL_CONTAINER_CONFIG_DIR."
    else
      print_success "MirrorNeuron OpenShell container config not found, skipping."
    fi
  else
    print_warning "Podman not installed, skipping image cleanup."
  fi

  if [ -n "$PODMAN_CLEANUP_MACHINE" ]; then
    mn_stop_empty_podman_machine "$PODMAN_CLEANUP_MACHINE"
  fi

  echo "" >&3
  print_success "MirrorNeuron uninstallation completed."
} </dev/null
