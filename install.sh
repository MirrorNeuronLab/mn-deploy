#!/usr/bin/env bash

set -euo pipefail

# Give streamed Linux installs a script path while keeping the streamed
# invocation's name and asset lookup behavior.
if [ -z "${BASH_SOURCE[0]:-}" ] && [ -z "${BASH_EXECUTION_STRING:-}" ] && [ "$(uname -s)" = "Linux" ]; then
  mn_streamed_installer="$(mktemp "${TMPDIR:-/tmp}/mn-install.XXXXXX")"
  trap 'rm -f "$mn_streamed_installer"' EXIT
  cat >"$mn_streamed_installer"
  MN_INSTALL_STREAM_NAME="$0" "$BASH" -euo pipefail "$mn_streamed_installer" "$@" </dev/null
  exit
fi

# Keep installer output visible even when a subcommand redirects stdout/stderr.
exec 3>&1

# =============================================================================
# COMPONENT VERSION AND IMAGE DEFAULTS — EDIT HERE
# =============================================================================
# These are the installer defaults, grouped by installation source so a release
# can advance one component without silently changing the others. A matching
# command-line option or component environment variable still takes precedence.
#
# Every artifact comes from the public GAR project below, each with its own
# version: Podman images (Core, Membrane), generic packages (Wasm clients, the
# web UI proxy, mn-sdk binaries, mn-motifs, mn-skills-wasm), the npm Web UI and
# the agent-skills pip index (mn-sdk wheel, skills). Skills are not installed
# here: the runtime installs them on demand from the versioned
# package-index/python-packages.toml that MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION
# selects. Do not duplicate its individual package pins here.

# MirrorNeuron releases by installation source.
# Core is a GAR Podman image.
MN_DEFAULT_CORE_VERSION="${MN_DEFAULT_CORE_VERSION:-v2.0.12}"
# The native client has its own release line.
MN_DEFAULT_CLIENT_VERSION="${MN_DEFAULT_CLIENT_VERSION:-v2.0.12}"
# mn-sdk: native host binaries and the Linux worker CLI (GAR generic mn-sdk)
# plus the authoring wheel (agent-skills pip index), always the same version.
MN_DEFAULT_SDK_VERSION="${MN_DEFAULT_SDK_VERSION:-v0.1.10}"
# The mn-motifs workflow catalog (GAR generic mn-motifs).
MN_DEFAULT_MOTIFS_VERSION="${MN_DEFAULT_MOTIFS_VERSION:-v2.0.12}"
# The mn-skills WIT components and components.json (GAR generic mn-skills-wasm).
# The runtime fetches components on demand; install.sh only records the version.
MN_DEFAULT_SKILLS_WASM_VERSION="${MN_DEFAULT_SKILLS_WASM_VERSION:-v2.0.12}"
MN_DEFAULT_CLI_VERSION="${MN_DEFAULT_CLI_VERSION:-v2.0.12}"
MN_DEFAULT_API_VERSION="${MN_DEFAULT_API_VERSION:-v2.0.12}"
MN_DEFAULT_WEB_UI_SERVER_VERSION="${MN_DEFAULT_WEB_UI_SERVER_VERSION:-v2.0.12}"
# Web UI is a GAR npm package (the installer strips the leading `v`).
MN_DEFAULT_WEB_UI_VERSION="${MN_DEFAULT_WEB_UI_VERSION:-v2.0.12}"
# Additional pip packages are selected from the versioned package index.
MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION="${MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION:-v2.0.12}"
# Membrane v2 context engine is a GAR Podman image.
MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION="${MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION:-v2.0.12}"

# Google Artifact Registry coordinates.
MN_DEFAULT_CORE_GAR_PROJECT="${MN_DEFAULT_CORE_GAR_PROJECT:-mirrorneuron-public-packages}"
MN_DEFAULT_CORE_GAR_LOCATION="${MN_DEFAULT_CORE_GAR_LOCATION:-us-central1}"
MN_DEFAULT_CORE_GAR_DOCKER_REPOSITORY="${MN_DEFAULT_CORE_GAR_DOCKER_REPOSITORY:-mirrorneuron-runtime}"
MN_DEFAULT_CORE_GAR_DOCKER_IMAGE_NAME="${MN_DEFAULT_CORE_GAR_DOCKER_IMAGE_NAME:-mirror-neuron-core}"
MN_DEFAULT_MEMBRANE_GAR_IMAGE="${MN_DEFAULT_MEMBRANE_GAR_IMAGE:-us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine}"
MN_DEFAULT_PIP_INDEX_URL="${MN_DEFAULT_PIP_INDEX_URL:-https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/}"
MN_DEFAULT_PYTHON_GAR_LOCATION="${MN_DEFAULT_PYTHON_GAR_LOCATION:-us-central1}"
MN_DEFAULT_PYTHON_GAR_REPOSITORY="${MN_DEFAULT_PYTHON_GAR_REPOSITORY:-agent-skills}"
MN_DEFAULT_WEB_UI_GAR_NPM_REPOSITORY="${MN_DEFAULT_WEB_UI_GAR_NPM_REPOSITORY:-mirrorneuron-npm}"
MN_DEFAULT_WEB_UI_NPM_REGISTRY="${MN_DEFAULT_WEB_UI_NPM_REGISTRY:-https://us-central1-npm.pkg.dev/mirrorneuron-public-packages/mirrorneuron-npm/}"

# Podman images started directly by the installer or generated Compose config.
MN_DEFAULT_REDIS_IMAGE="${MN_DEFAULT_REDIS_IMAGE:-docker.io/library/redis:8}"
# These upstream images intentionally retain their existing mutable `latest`
# policy. Replace `latest` with a release tag or digest here to pin them.
MN_DEFAULT_SYNCTHING_IMAGE="${MN_DEFAULT_SYNCTHING_IMAGE:-docker.io/syncthing/syncthing:latest}"
# The WAC release and the platform digests in mn_install_wac are one pin.
MN_WAC_VERSION="v0.12.0"

# Python toolchain. Leave MN_DEFAULT_UV_VERSION empty to preserve the upstream
# installer’s current-release behavior; set it to a uv release to pin it.
MN_DEFAULT_MANAGED_PYTHON_VERSION="${MN_DEFAULT_MANAGED_PYTHON_VERSION:-3.12}"
MN_MANAGED_PYTHON_VERSION="${MN_MANAGED_PYTHON_VERSION:-$MN_DEFAULT_MANAGED_PYTHON_VERSION}"
MN_DEFAULT_UV_VERSION="${MN_DEFAULT_UV_VERSION:-}"

# Model artifacts referenced by generated Compose configuration.
MN_DEFAULT_LLM_MODEL_RUNNER_MODEL="${MN_DEFAULT_LLM_MODEL_RUNNER_MODEL:-nemotron-3.5-bolt-e4b:q4_k_m}"

MN_INSTALL_MODE_EXPLICIT=N
if [ -n "${MN_INSTALL_MODE:-}" ]; then MN_INSTALL_MODE_EXPLICIT=Y; fi
MN_INSTALL_MODE="${MN_INSTALL_MODE:-binary}"
MN_INSTALL_HELP_REQUESTED="N"
MN_INSTALL_HELP_ALL="N"
MN_INSTALL_VERBOSE="${MN_INSTALL_VERBOSE:-N}"
MN_INSTALL_RESET="N"
MN_RESET_MODEL_POLICY=clear
MN_INSTALL_DETECT_ONLY="N"
MN_INSTALL_START_PODMAN="N"
MN_INSTALL_CONNECT_COMMAND=""
MN_NO_RUNTIME="N"
MN_RUNTIME_ONLY="N"
MN_INSTALL_ROLE="full"
# The installer release has its own tag. It selects the versioned support
# snapshot while the component pins above select each published artifact.
MN_DEFAULT_INSTALL_VERSION="${MN_DEFAULT_INSTALL_VERSION:-v2.0.12}"
MN_DEFAULT_BLUEPRINT_HOST_URL="${MN_DEFAULT_BLUEPRINT_HOST_URL:-https://mn-blueprint-catalog-405629702817.us-central1.run.app}"
# Temporary shared access for fresh production installs; not a per-user secret.
MN_DEFAULT_BLUEPRINT_HOST_TOKEN="mn-blueprint-host-temporary-v1-20261214"
# Support snapshots can advance independently when repairing component packages.
MN_DEFAULT_INSTALL_SUPPORT_VERSION="${MN_DEFAULT_INSTALL_SUPPORT_VERSION:-v2.0.12}"
MN_INSTALL_VERSION="${MN_INSTALL_VERSION:-}"
MN_INSTALL_SCRIPT_NAME="$(basename "$0")"
if [ -z "${BASH_SOURCE[0]:-}" ] || [ -n "${MN_INSTALL_STREAM_NAME:-}" ]; then MN_INSTALL_SCRIPT_NAME=install.sh; fi
MN_INSTALL_ARGS=()

# Keep the release entrypoint self-contained for curl | bash.
# Only stage boundaries and actionable messages appear in the default output.
BOLD="" DIM="" RED="" GREEN="" YELLOW="" CYAN="" RESET=""
if [ -t 3 ] && [ -z "${NO_COLOR+x}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
  ESC="$(printf '\033')"
  BOLD="${ESC}[1m" DIM="${ESC}[2m" RED="${ESC}[31m" GREEN="${ESC}[32m"
  YELLOW="${ESC}[33m" CYAN="${ESC}[36m" RESET="${ESC}[0m"
fi
MN_INSTALL_STAGE=0
MN_INSTALL_STAGES=3
MN_INSTALL_STARTED=$SECONDS
MN_INSTALL_CLIENT_COMPONENTS=""

function mn_ui_animated() {
  [ -t 3 ] && [ -z "${NO_COLOR+x}" ] && [ "${TERM:-dumb}" != "dumb" ] && [ "$MN_INSTALL_VERBOSE" != "Y" ]
}

function mn_ui_clear_line() {
  if mn_ui_animated; then printf '\r\033[2K' >&3; fi
}

function print_header() {
  local version="${MN_INSTALL_VERSION:-$MN_DEFAULT_INSTALL_VERSION}"
  if [ -t 3 ] && [ "${TERM:-dumb}" != "dumb" ]; then
    printf '\n%s%s' "$CYAN" "$BOLD" >&3
    cat >&3 <<'MN_BANNER'
   __  __  _
  |  \/  |(_) _ __  _ __   ___   _ __  _ __    ___  _   _  _ __   ___   _ __
  | |\/| || || '__|| '__| / _ \ | '__|| '_ \  / _ \| | | || '__| / _ \ | '_ \
  | |  | || || |   | |   | (_) || |   | | | ||  __/| |_| || |   | (_) || | | |
  |_|  |_||_||_|   |_|    \___/ |_|   |_| |_| \___| \__,_||_|    \___/ |_| |_|
MN_BANNER
    printf '%s  %sInstaller %s%s\n\n' "$RESET" "$DIM" "$version" "$RESET" >&3
  else
    printf '\n  OtterDesk Installer\n  %s\n' "$version" >&3
  fi
}

function print_detail() {
  if [ "$MN_INSTALL_VERBOSE" = "Y" ]; then
    printf '    %s%s%s\n' "$DIM" "$1" "$RESET" >&3
  fi
}

function print_step() {
  print_detail "$1"
}

function print_success() {
  mn_ui_clear_line
  printf '%s✓%s %s\n' "${GREEN}${BOLD}" "$RESET" "$1" >&3
}

function print_error() {
  mn_ui_clear_line
  printf '%serror:%s %s\n' "${RED}${BOLD}" "$RESET" "$1" >&3
}

function print_warning() {
  mn_ui_clear_line
  printf '%swarning:%s %s\n' "${YELLOW}${BOLD}" "$RESET" "$1" >&3
}

function mn_print_stage() {
  MN_INSTALL_STAGE=$((MN_INSTALL_STAGE + 1))
  printf '%s==>%s [%s/%s] %s\n' "${CYAN}${BOLD}" "$RESET" "$MN_INSTALL_STAGE" "$MN_INSTALL_STAGES" "$1" >&3
}

function mn_print_stage_result() {
  printf '  %s✓%s %-22s %s\n' "${GREEN}${BOLD}" "$RESET" "$1" "$2" >&3
}

function mn_report_system() {
  local os arch platform ram="" gpu="" vendor device
  mn_print_stage "Checking the system"
  os="$(uname -s)"
  arch="$(uname -m)"
  platform="$os · $arch"
  case "$os" in
  Darwin)
    platform="macOS · $arch"
    if [ "$arch" = arm64 ] || [ "$arch" = aarch64 ]; then
      platform="macOS · Apple Silicon"
      gpu="Metal GPU (host)"
    fi
    ram="$(sysctl -n hw.memsize 2>/dev/null | LC_ALL=C awk '/^[0-9]+$/ {printf "%.1f GiB RAM", $1 / 1073741824}' 2>/dev/null || true)"
    ;;
  Linux)
    ram="$(LC_ALL=C awk '$1 == "MemTotal:" {printf "%.1f GiB RAM", $2 / 1048576; exit}' /proc/meminfo 2>/dev/null || true)"
    if [ -d "$MN_NVIDIA_GPUS_DIR" ]; then gpu="NVIDIA GPU"; fi
    for device in /sys/class/drm/card[0-9]*/device/vendor; do
      if [ -n "$gpu" ]; then break; fi
      if [ ! -r "$device" ] || ! IFS= read -r vendor <"$device"; then
        continue
      fi
      case "$vendor" in
      0x10de) gpu="NVIDIA GPU" ;;
      0x1002) gpu="AMD GPU" ;;
      0x8086) gpu="Intel GPU" ;;
      *) gpu="GPU present" ;;
      esac
    done
    ;;
  esac
  mn_print_stage_result "System detected" "$platform"
  mn_print_stage_result "Hardware detection" "${gpu:-GPU not detected}${ram:+ · $ram}"
}

# Capture chatty external tools without hiding failure details or changing their
# status. Logs live in the installer's private temporary directory.
function mn_run_logged() {
  local label="$1" status command_umask log_dir="${TMPDIR:-/tmp}/mirror_neuron_install"
  shift
  if [ "$MN_INSTALL_VERBOSE" = "Y" ]; then
    "$@"
    return $?
  fi
  local log_file="${log_dir}/${label//[^A-Za-z0-9_.-]/_}.$$.log"
  mkdir -p "$log_dir"
  if (
    command_umask="$(umask)"
    umask 077
    exec >"$log_file" 2>&1 || exit $?
    umask "$command_umask"
    "$@"
  ); then
    rm -f "$log_file"
    return 0
  else
    status=$?
  fi
  print_error "$label failed. Details: $log_file"
  printf '  Re-run with --verbose for command output.\n' >&3
  return "$status"
}

function spinner() {
  local pid=$1 msg=$2 started=$SECONDS status=0 frame=0
  local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  if mn_ui_animated; then
    while kill -0 "$pid" 2>/dev/null; do
      printf '\r\033[2K  %s%s%s %s (%ss)' "$CYAN" "${frames[$frame]}" "$RESET" "$msg" "$((SECONDS - started))" >&3
      frame=$(((frame + 1) % ${#frames[@]}))
      sleep 0.1
    done
    mn_ui_clear_line
  fi
  wait "$pid" || status=$?
  if [ "$status" -ne 0 ]; then
    print_error "$msg failed."
    exit "$status"
  fi
  print_detail "$msg completed in $((SECONDS - started))s."
}

function ask() {
  local prompt="$1" default="$2" answer suffix input_fd=0
  if [ "$NON_INTERACTIVE" = "Y" ]; then
    printf '%s\n' "$default"
    return
  fi
  case "$default" in
  Y) suffix="Y/n" ;;
  N) suffix="y/N" ;;
  *) suffix="$default" ;;
  esac
  # curl | bash needs /dev/tty; a pipe or CI without a controlling terminal
  # must still support scripted input, and must fail clearly on EOF.
  if [ ! -t 0 ] && { exec 4</dev/tty; } 2>/dev/null; then input_fd=4; fi
  while true; do
    printf '  %s [%s]: ' "$prompt" "$suffix" >&3
    if ! IFS= read -r answer <&"$input_fd"; then
      [ "$input_fd" -ne 4 ] || exec 4<&-
      printf '\n' >&3
      print_error "No input available. Run with --yes for defaults, or --interactive in a terminal."
      return 1
    fi
    [ -n "$answer" ] || answer="$default"
    case "$answer" in
    [Yy] | [Yy][Ee][Ss]) answer="Y" ;;
    [Nn] | [Nn][Oo]) answer="N" ;;
    *)
      printf '  Enter y or n, or press Enter to accept the default.\n' >&3
      continue
      ;;
    esac
    [ "$input_fd" -ne 4 ] || exec 4<&-
    printf '%s\n' "$answer"
    return
  done
}

function print_unified_usage() {
  cat >&3 <<EOF
OtterDesk Installer

Usage: ./$MN_INSTALL_SCRIPT_NAME [options]

Install the client and a local Podman runtime from released packages, or select either part.
The client uses Wasmtime. The runtime uses Podman with Python and Git inside its containers.
Component choices use defaults. sudo can prompt in a terminal to install Podman.

Common options:
  --no-runtime       Client mode: CLI, API and client support. Home: ~/.mn.
  --runtime-only     Runtime mode: execution services only. Home: ~/.mn-runtime.
                     Override either home with MN_HOME.
  --interactive      Choose components and startup interactively.
  --yes, -y          Use component defaults and require non-interactive sudo.
  --no-start         Prepare selected services without starting them.
  --no-web-ui        Skip the Web UI.
  --version TAG      Client mode: select artifacts. Full mode: installer label.
  --catalog MODE     Blueprint catalog: github (default), local, or host.
  --reset            Permanently clear existing data; always requires typing YES.
  --start-podman     Start an existing Podman installation and exit.
  --detect-only      Print installation status as JSON without making changes.
  -v, --verbose      Show component details and diagnostics.
  -h, --help         Show this help.
  --help-all         Show the full option reference for this installer.

Examples:
  ./$MN_INSTALL_SCRIPT_NAME --no-runtime
  ./$MN_INSTALL_SCRIPT_NAME --interactive

Runtime home: ~/.mn. Set MN_HOME to choose another directory.
EOF
}

function print_extended_usage() {
  cat >&3 <<EOF
OtterDesk Installer: full option reference

Installation controls:
  --no-runtime         Client mode: install CLI/API for remote execution only.
  --runtime-only       Runtime mode: execution services without CLI/API or Web UI.
                       Default home: ~/.mn-runtime.
  --start-podman       Start existing Podman only; install nothing.
  --detect-only        Print installation status as JSON; make no changes.
  --reset              Permanently clear existing data; always requires typing YES.
  --help-all           Show the full release installer reference.
  --catalog MODE       Blueprint catalog: github (default), local, or production host.
  MN_HOME=/path        Override the installation home (runtime default: ~/.mn).

Component options follow. Use --interactive to choose components.

EOF
}

# =============================================================================
# PODMAN INSTALLATION AND STARTUP
# =============================================================================

function mn_podman_admin() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif [ "${MN_PODMAN_SUDO_NON_INTERACTIVE:-Y}" = N ]; then
    sudo "$@"
  else
    sudo -n "$@"
  fi
}

function mn_install_podman_cli() {
  print_step "Installing the Podman CLI"
  case "$(uname -s)" in
  Darwin)
    if [ "${MN_INSTALL_MODE:-}" != binary ] && command -v brew >/dev/null 2>&1; then
      # Newer Homebrew asks by default; older versions use HOMEBREW_ASK to opt in.
      HOMEBREW_NO_ASK=1 HOMEBREW_ASK="" brew install --formula podman
      return
    fi
    (
      local pkg_dir package
      pkg_dir="$(mktemp -d)" || exit 1
      trap 'rm -rf "$pkg_dir"' EXIT
      package="$pkg_dir/podman.pkg"
      curl -fsSL --retry 3 https://github.com/containers/podman/releases/download/v5.6.2/podman-installer-macos-universal.pkg -o "$package" || exit 1
      printf '%s  %s\n' 0640ac3ac9351f76360ada0bf8bce905c13f68f1d212fb593a686e133064b7ce "$package" | shasum -a 256 -c - || exit 1
      mn_podman_admin /usr/sbin/installer -pkg "$package" -target /
    ) || return 1
    export PATH="/opt/podman/bin:$PATH"
    return 0
    ;;
  Linux)
    if command -v apt-get >/dev/null 2>&1; then
      local recommends=--no-install-recommends
      if [ "$(id -u)" -ne 0 ]; then
        # Debian and Ubuntu package rootless UID mapping and networking as Recommends.
        recommends=--install-recommends
      fi
      mn_podman_admin apt-get update && mn_podman_admin apt-get install -y "$recommends" podman
      return
    elif command -v dnf >/dev/null 2>&1; then
      mn_podman_admin dnf install -y --setopt=install_weak_deps=False podman
      return
    elif command -v pacman >/dev/null 2>&1; then
      mn_podman_admin pacman -S --needed --noconfirm podman
      return
    fi
    ;;
  esac
  print_error "Install the Podman CLI for this platform and rerun the installer."
  return 1
}

# Podman's remote client and machine startup can wait forever when a VM fails
# to boot. Use a Bash 3.2 watchdog; macOS does not ship GNU timeout, and Python
# may not have been installed yet. Keep this helper in sync with uninstall.sh.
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

# Bind mounts are resolved by the engine. On a Mac this is the socket inside
# the Podman machine, even though the client connects via a forwarded socket.
function mn_resolve_podman_socket() {
  local socket_path="${PODMAN_HOST_SOCKET:-}"
  if [ -z "$socket_path" ]; then
    socket_path="$(mn_podman_query info --format '{{.Host.RemoteSocket.Path}}')" || return 1
  fi
  socket_path="${socket_path#unix://}"
  if [[ "$socket_path" != /* || "$socket_path" == *:* ||
    "$socket_path" == *$'\n'* || "$socket_path" == *$'\r'* ]]; then
    print_error "Expected an absolute Podman API socket path. Check PODMAN_HOST_SOCKET or podman info."
    return 1
  fi
  printf '%s\n' "$socket_path"
}

# Keep these machine helpers in sync with uninstall.sh, which ships separately.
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
    if [ "${MN_INSTALL_VERBOSE:-N}" = Y ]; then printf '%s\n' "$output" >&3; fi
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

function mn_start_podman() {
  local mode="${1:-only}" host_os socket_path machine machines
  if ! command -v podman >/dev/null 2>&1; then
    print_error "Podman CLI is missing. Install Podman or run the runtime installer."
    return 1
  fi
  host_os="$(uname -s)"
  case "$host_os" in
  Darwin | MINGW* | MSYS* | CYGWIN*)
    if ! mn_podman_query info >/dev/null 2>&1; then
      if [ -n "${CONTAINER_HOST:-}" ] || ! machine="$(mn_podman_connection_machine)"; then
        print_error "The selected Podman connection is unreachable. Check it with podman info."
        return 1
      fi
      if [ -z "$machine" ]; then
        machines="$(mn_podman_query machine list --quiet)" || return 1
        if [ -n "$machines" ]; then
          print_error "No default Podman connection is selected. Check podman system connection list."
          return 1
        fi
        if [ "$mode" != install ]; then
          print_error "No Podman machine is configured. Run podman machine init first."
          return 1
        fi
        podman machine init --memory 8192 </dev/null || return 1
        machine=podman-machine-default
      fi
      mn_start_podman_machine "$machine" || return 1
    fi
    ;;
  Linux)
    mn_podman_query info >/dev/null || return 1
    socket_path="$(mn_resolve_podman_socket)" || return 1
    if [ -z "${CONTAINER_HOST:-}${CONTAINER_CONNECTION:-}" ] && [ ! -S "$socket_path" ]; then
      if [ "$(id -u)" -eq 0 ]; then
        systemctl start podman.socket || return 1
      else
        systemctl --user start podman.socket || return 1
      fi
    fi
    mn_podman_query info >/dev/null || return 1
    ;;
  *)
    print_error "Unsupported Podman host OS: $host_os"
    return 1
    ;;
  esac
  [ "$mode" != only ] || print_success "Podman is ready."
}

function mn_ensure_podman_for_install() {
  if ! command -v podman >/dev/null 2>&1; then
    mn_install_podman_cli || return 1
  fi
  mn_start_podman install || return 1
  PODMAN_HOST_SOCKET="$(mn_resolve_podman_socket)" || return 1
  export PODMAN_HOST_SOCKET
}

# Linux paths used by the GPU check. Tests replace them after sourcing this file.
MN_NVIDIA_GPUS_DIR=/proc/driver/nvidia/gpus
MN_NVIDIA_CDI_SPEC=/var/run/cdi/nvidia.yaml
MN_NVIDIA_CDI_ENV=/etc/nvidia-container-toolkit/nvidia-cdi-refresh.env

# Return 1 only when Podman reports that it can't find the NVIDIA devices. It
# looks them up before it starts the command, so an empty folder is enough and
# no image is needed. The command itself never exists.
function mn_podman_finds_nvidia_gpus() {
  local root output
  root="$(mktemp -d "${TMPDIR:-/tmp}/mn-gpu-check.XXXXXXXX")" || return 0
  output="$(LC_ALL=C mn_podman_with_timeout 20 run --rm --network none \
    --device nvidia.com/gpu=all --rootfs "$root" /mn-gpu-check 2>&1 || true)"
  # Rootless Podman can leave folders that only its own namespace can remove.
  rm -rf --one-file-system -- "$root" 2>/dev/null ||
    podman unshare rm -rf --one-file-system -- "$root" 2>/dev/null || true
  case "$output" in
  *"unresolvable CDI devices"*) return 1 ;;
  esac
}

# Podman 4, which Ubuntu 24.04 installs, rejects NVIDIA's device file when it has
# the additionalGids field. Ask NVIDIA's refresh service to leave the field out.
# The service reads this setting again after each driver or toolkit update.
function mn_configure_nvidia_cdi() {
  local flag=no-additional-gids-for-device-nodes name=NVIDIA_CTK_CDI_GENERATE_FEATURE_FLAGS flags=""
  if [ -r "$MN_NVIDIA_CDI_ENV" ]; then
    flags="$(sed -n "s/^${name}=//p" "$MN_NVIDIA_CDI_ENV" | tail -n 1 | tr -d "\"'")"
  fi
  case ",$flags," in
  *",$flag,"*) ;;
  *)
    # The last assignment wins, so keep any flags that are already set. The
    # leading newline protects a last line that has no line ending.
    printf '\n%s=%s\n' "$name" "${flags:+$flags,}$flag" |
      mn_podman_admin tee -a "$MN_NVIDIA_CDI_ENV" >/dev/null || return 1
    ;;
  esac
  mn_podman_admin systemctl restart nvidia-cdi-refresh.service
}

# GPU workers get their GPUs from Podman as CDI devices. A computer without a
# working GPU setup can still run every other job, so this never fails the install.
function mn_prepare_podman_gpus() {
  if [ "$(uname -s)" != Linux ] || [ ! -d "$MN_NVIDIA_GPUS_DIR" ] ||
    [ -n "${CONTAINER_HOST:-}${CONTAINER_CONNECTION:-}" ]; then
    return 0
  fi
  if mn_podman_finds_nvidia_gpus; then return 0; fi
  if grep -q additionalGids "$MN_NVIDIA_CDI_SPEC" 2>/dev/null &&
    systemctl cat nvidia-cdi-refresh.service >/dev/null 2>&1; then
    printf '==> Making the NVIDIA GPU available to Podman (needs administrator access)\n' >&3
    if mn_configure_nvidia_cdi && mn_podman_finds_nvidia_gpus; then
      mn_print_stage_result "GPU" "available to Podman"
      return 0
    fi
  fi
  print_warning "Podman can't use this computer's NVIDIA GPU, so GPU jobs won't run here. Other jobs aren't affected."
  printf 'Next: follow "GPU jobs" in the mn-deploy README, then rerun the installer.\n' >&3
}

# A blueprint step that must run on this computer uses a sandbox built on these
# tools. Everything else runs in containers that bring their own, so this only reports.
function mn_check_native_sandbox() {
  [ "$(uname -s)" = Linux ] || return 0
  local tool missing=""
  for tool in bwrap socat rg; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
  done
  if [ -z "$missing" ]; then
    bwrap --unshare-user --ro-bind / / true >/dev/null 2>&1 && return 0
    print_warning "This computer doesn't let bubblewrap create user namespaces, so steps that must run on the computer itself won't start. Other jobs aren't affected."
  else
    print_warning "Steps that must run on the computer itself need these commands:$missing. Other jobs aren't affected."
  fi
  printf 'Next: follow "Steps that run on this computer" in the mn-deploy README.\n' >&3
}

function mn_prepare_runtime_podman() {
  mn_ensure_podman_for_install || return 1
  local rootless container_uid container_gid
  rootless="$(mn_podman_query info --format '{{.Host.Security.Rootless}}')" || return 1
  if [ "$rootless" = true ]; then
    # UID/GID 0 inside the default rootless namespace map to the invoking user.
    container_uid=0
    container_gid=0
  else
    container_uid="$(id -u)"
    container_gid="$(id -g)"
    if [ -z "${OPENSHELL_GATEWAY_DOCKER_GROUP:-}" ] && [ -S "$PODMAN_HOST_SOCKET" ]; then
      OPENSHELL_GATEWAY_DOCKER_GROUP="$(stat -c '%g' "$PODMAN_HOST_SOCKET" 2>/dev/null || stat -f '%g' "$PODMAN_HOST_SOCKET" 2>/dev/null || true)"
    fi
  fi
  OPENSHELL_GATEWAY_DOCKER_GROUP="${OPENSHELL_GATEWAY_DOCKER_GROUP:-0}"
  MN_SYNCTHING_UID="${MN_SYNCTHING_UID:-$container_uid}"
  MN_SYNCTHING_GID="${MN_SYNCTHING_GID:-$container_gid}"
}

# =============================================================================
# READ-ONLY RUNTIME DETECTION
# =============================================================================

function mn_detect_version_is_valid() {
  local version="$1"
  local version_regex='^v(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)([-+][0-9A-Za-z.-]+)?$'

  [[ "$version" =~ $version_regex ]]
}

function mn_detect_version_from_metadata() {
  local metadata_file="$1"
  local version=""

  [ -r "$metadata_file" ] || return 1
  version="$(sed -n 's/^[[:space:]]*"core_release_tag"[[:space:]]*:[[:space:]]*"\([^"]*\)"[[:space:]]*,\{0,1\}[[:space:]]*$/\1/p' "$metadata_file" | head -n 1)"
  mn_detect_version_is_valid "$version" || return 1
  printf '%s' "$version"
}

function mn_detect_version_from_podman() {
  local image=""
  local version=""

  image="$(podman container inspect --format '{{.Config.Image}}' mirror-neuron-core 2>/dev/null || true)"
  if [ -n "$image" ]; then
    version="$(podman image inspect --format '{{ index .Config.Labels "org.opencontainers.image.version" }}' "$image" 2>/dev/null || true)"
  fi
  if [ -z "$version" ]; then
    version="$(podman image inspect --format '{{ index .Config.Labels "org.opencontainers.image.version" }}' mirror-neuron-core:latest 2>/dev/null || true)"
  fi
  mn_detect_version_is_valid "$version" || return 1
  printf '%s' "$version"
}

function mn_detect_version_from_cli() {
  local cli="$1"
  local output=""
  local version=""

  [ -x "$cli" ] || return 1
  output="$(MN_DISABLE_UPDATE_CHECK=1 "$cli" --version 2>/dev/null || true)"
  version="$(printf '%s\n' "$output" | sed -n 's/.*\(v\{0,1\}[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\([-+][0-9A-Za-z.-][0-9A-Za-z.-]*\)\{0,1\}\).*/\1/p' | head -n 1)"
  [ -n "$version" ] || return 1
  case "$version" in
  v*) ;;
  *) version="v${version}" ;;
  esac
  mn_detect_version_is_valid "$version" || return 1
  printf '%s' "$version"
}

function mn_detect_runtime_is_ready() {
  local cli="$1"
  local report=""

  [ -x "$cli" ] || return 1
  if report="$(MN_DISABLE_UPDATE_CHECK=1 "$cli" status --json 2>/dev/null)"; then
    return 0
  fi
  if printf '%s' "$report" | grep -q 'MN_NODE_IDENTITY_INVALID'; then
    MN_DETECT_IDENTITY_INVALID="Y"
  fi
  return 1
}

function mn_has_runtime_files() {
  local home="$1"
  [ -f "$home/install_metadata.json" ] || [ -f "$home/docker-compose.yml" ] ||
    [ -f "$home/docker-compose.env" ] || [ -x "$home/bin/mn-runtime" ] ||
    [ -x "$home/venv/bin/mn-runtime" ] || [ -x "$home/venv/bin/mn" ] ||
    { [ -x "$home/bin/mn" ] && [ ! -L "$home/client-current" ]; }
}

function mn_detect_runtime() {
  local install_dir="${MN_HOME:-${HOME}/.mn}"
  local metadata_file="${install_dir}/install_metadata.json"
  local detected_role="$MN_INSTALL_ROLE"
  if [ -f "$metadata_file" ] && grep -Eq '"install_role"[[:space:]]*:[[:space:]]*"runtime"' "$metadata_file"; then detected_role="runtime"; fi
  if [ "$MN_NO_RUNTIME" = "Y" ] || mn_is_client_home "$install_dir"; then
    local client_installed=false client_version=null
    if mn_is_client_home "$install_dir" && [ -x "$install_dir/bin/mn" ] && [ -x "$install_dir/bin/mn-api" ]; then
      client_installed=true
      client_version="$(sed -n 's/.*"cli_version": "\([v0-9.a-z-]*\)".*/"\1"/p' "$metadata_file" | head -n 1)"
      client_version="${client_version:-null}"
    fi
    printf '{"installed":%s,"install_role":"client","running":false,"runtime_ready":false,"status":"client","version":%s,"podman_installed":null,"podman_running":null}\n' "$client_installed" "$client_version"
    return
  fi
  local installed="false"
  local running="false"
  local runtime_ready="false"
  local status="not_installed"
  local version=""
  local podman_installed="false"
  local podman_running="false"
  local core_container_exists="N"
  local cli=""
  local MN_DETECT_IDENTITY_INVALID="N"

  if command -v podman >/dev/null 2>&1; then
    podman_installed="true"
    if podman info >/dev/null 2>&1; then
      podman_running="true"
      if podman container inspect mirror-neuron-core >/dev/null 2>&1; then
        core_container_exists="Y"
      fi
    fi
  fi

  if mn_has_runtime_files "$install_dir" || [ "$core_container_exists" = "Y" ]; then
    installed="true"
  fi

  if [ -x "${install_dir}/bin/mn-runtime" ]; then
    cli="${install_dir}/bin/mn-runtime"
  elif [ -x "${install_dir}/venv/bin/mn-runtime" ]; then
    cli="${install_dir}/venv/bin/mn-runtime"
  fi

  if [ "$installed" = "true" ] && [ -n "$cli" ] && mn_detect_runtime_is_ready "$cli"; then
    runtime_ready="true"
  fi

  if [ "$installed" = "true" ]; then
    if [ "$podman_running" != "true" ]; then
      running="null"
      status="podman_not_running"
    elif [ "$(podman container inspect --format '{{.State.Running}}' mirror-neuron-core 2>/dev/null || true)" = "true" ]; then
      running="true"
      status="running"
    else
      status="stopped"
    fi
  fi

  if [ "$MN_DETECT_IDENTITY_INVALID" = "Y" ] && [ "$podman_running" = "true" ]; then
    status="identity_invalid"
  fi
  version="$(mn_detect_version_from_metadata "$metadata_file" || true)"
  if [ -z "$version" ] && [ "$podman_running" = "true" ]; then
    version="$(mn_detect_version_from_podman || true)"
  fi
  if [ -z "$version" ]; then
    [ -z "$cli" ] || version="$(mn_detect_version_from_cli "$cli" || true)"
  fi

  if [ -n "$version" ]; then
    printf '{"installed":%s,"install_role":"%s","running":%s,"runtime_ready":%s,"status":"%s","version":"%s","podman_installed":%s,"podman_running":%s}\n' \
      "$installed" "$detected_role" "$running" "$runtime_ready" "$status" "$version" "$podman_installed" "$podman_running"
  else
    printf '{"installed":%s,"install_role":"%s","running":%s,"runtime_ready":%s,"status":"%s","version":null,"podman_installed":%s,"podman_running":%s}\n' \
      "$installed" "$detected_role" "$running" "$runtime_ready" "$status" "$podman_installed" "$podman_running"
  fi
}

function mn_validate_version_tag_or_exit() {
  local tag="$1"
  local semver_tag_regex='^v(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)(-(alpha|beta|rc)[.](0|[1-9][0-9]*))?$'

  if [[ ! "$tag" =~ $semver_tag_regex ]]; then
    echo "install.sh: invalid release version '$tag'. Expected vMAJOR.MINOR.PATCH or vMAJOR.MINOR.PATCH-rc.N." >&3
    exit 1
  fi
}

function mn_package_version_from_tag() {
  local tag="$1"
  local version="${tag#v}"
  version="${version/-alpha./a}"
  version="${version/-beta./b}"
  version="${version/-rc./rc}"
  printf '%s' "$version"
}

function mn_web_ui_package_version_from_tag() {
  local tag="$1"
  printf '%s' "${tag#v}"
}

function mn_default_membrane_engine_tag() {
  printf '%s' "$MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION"
}

function mn_run_uv_installer() {
  local installer="$1"
  local target_dir="$2"

  if [ -n "$MN_DEFAULT_UV_VERSION" ]; then
    UV_UNMANAGED_INSTALL="$target_dir" UV_VERSION="$MN_DEFAULT_UV_VERSION" sh "$installer"
  else
    UV_UNMANAGED_INSTALL="$target_dir" sh "$installer"
  fi
}

function mn_install_support_asset_path() {
  local relative_path="$1"
  local support_version="${MN_INSTALL_SUPPORT_VERSION:-${MN_INSTALL_VERSION:-}}"
  if [ "$relative_path" = "package-index/python-packages.toml" ]; then
    support_version="${PACKAGE_INDEX_VERSION:-$support_version}"
  fi
  if [ -n "$support_version" ]; then
    printf 'install_support/%s/%s' "$support_version" "$relative_path"
  else
    printf '%s' "$relative_path"
  fi
}

# The remote client loads credentials for every configured registry, even for
# cached images. Give public and local-only operations their own auth file.
function mn_anonymous_podman() (
  local action="$1"
  shift
  mn_podman_authfile="$(mktemp "${TMPDIR:-/tmp}/mn-podman-auth.XXXXXXXX")" || return 1
  trap 'rm -f "$mn_podman_authfile"' EXIT
  printf '{"auths":{}}\n' >"$mn_podman_authfile" || return 1
  podman "$action" --authfile "$mn_podman_authfile" "$@"
)

function mn_pull_public_gar_image() {
  local image="$1"
  case "$image" in
  us-central1-docker.pkg.dev/mirrorneuron-public-packages/*)
    mn_run_logged "Podman image download" mn_anonymous_podman pull "$image"
    ;;
  *) mn_run_logged "Podman image download" podman pull "$image" ;;
  esac
}

function mn_prepare_installer_paths() {
  MN_EXISTING_INSTALL="N"
  # A failed runtime setup can leave a ready client and download directories.
  if mn_has_runtime_files "$INSTALL_DIR" || [ -e "$VENV_DIR" ] || [ -L "$VENV_DIR" ]; then
    MN_EXISTING_INSTALL="Y"
  fi
  # Keep downloads, logs and package caches away from macOS protected folders.
  mkdir -p "$INSTALL_DIR/tmp" "$INSTALL_DIR/cache"
  export TMPDIR="$INSTALL_DIR/tmp"
  export PIP_CACHE_DIR="$INSTALL_DIR/cache/pip"
  export UV_PYTHON_BIN_DIR="$INSTALL_DIR/bin"
}

function mn_shell_quote() {
  local value="$1" syntax="${2:-posix}" character
  case "$value" in
  '' | *[!a-zA-Z0-9_./-]*)
    printf "'"
    while [ -n "$value" ]; do
      character="${value:0:1}"
      value="${value:1}"
      if [ "$syntax" = "fish" ] && { [ "$character" = "\\" ] || [ "$character" = "'" ]; }; then
        printf '\\%s' "$character"
      elif [ "$character" = "'" ]; then
        printf '%s' "'\\''"
      else
        printf '%s' "$character"
      fi
    done
    printf "'"
    ;;
  *) printf '%s' "$value" ;;
  esac
}

function mn_shell_environment_content() {
  local runtime_home="$1" syntax="$2" destination="$3" home_value
  home_value="$(mn_shell_quote "$runtime_home" "$syntax")"
  if [ "$destination" = "profile" ] && [ "$runtime_home" = "$HOME/.mn" ]; then
    # Expand HOME when the generated profile is sourced, not during install.
    # shellcheck disable=SC2016
    home_value='"$HOME/.mn"'
  fi
  if [ "$syntax" = "fish" ]; then
    printf 'set -gx MN_HOME %s\n' "$home_value"
    cat <<'EOF'
if not contains -- "$MN_HOME/bin" $PATH
    set -gx PATH "$MN_HOME/bin" $PATH
end
EOF
  else
    printf 'export MN_HOME=%s\n' "$home_value"
    cat <<'EOF'
case ":${PATH:-}:" in
    *":$MN_HOME/bin:"*) ;;
    *) export PATH="$MN_HOME/bin:$PATH" ;;
esac
EOF
  fi
}

# Resolve the login shell, not Bash running this script (including curl | bash).
function mn_login_shell() {
  local login_shell="${SHELL:-}" user_name
  if [ -z "$login_shell" ]; then
    user_name="$(id -un)"
    if command -v getent >/dev/null 2>&1; then
      login_shell="$(getent passwd "$user_name" 2>/dev/null | awk -F: 'NR == 1 {print $7}' || true)"
    elif command -v dscl >/dev/null 2>&1; then
      login_shell="$(dscl . -read "/Users/$user_name" UserShell 2>/dev/null | awk 'NR == 1 {print $2}' || true)"
    fi
    if [ -z "$login_shell" ] && [ -r /etc/passwd ]; then
      login_shell="$(awk -F: -v user="$user_name" '$1 == user {print $7; exit}' /etc/passwd || true)"
    fi
  fi
  printf '%s' "${login_shell##*/}"
}

# Replace only our marked block. Preserve dotfile symlinks and permissions, and
# publish the complete file atomically without running any user startup code.
function mn_update_shell_profile() (
  local profile="$1" runtime_home="$2" syntax="$3" target hops=0 temporary=""
  while [ -L "$profile" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 40 ] || return 1
    target="$(readlink "$profile")" || return 1
    case "$target" in
    /*) profile="$target" ;;
    *) profile="$(dirname "$profile")/$target" ;;
    esac
  done
  if [ -e "$profile" ]; then
    [ -f "$profile" ] && [ -r "$profile" ] && [ -w "$profile" ] || return 1
  fi
  mkdir -p "$(dirname "$profile")" || return 1
  temporary="$(mktemp "${profile}.mn.XXXXXX")" || return 1
  trap 'rm -f "$temporary"' EXIT
  if [ -f "$profile" ]; then
    cp -p "$profile" "$temporary" || return 1
    awk '
            $0 == "# >>> MirrorNeuron shell environment >>>" { managed = 1; next }
            $0 == "# <<< MirrorNeuron shell environment <<<" { managed = 0; next }
            managed { next }
            { print }
            END { if (managed) exit 1 }
        ' "$profile" >"$temporary" || return 1
  fi
  {
    printf '# >>> MirrorNeuron shell environment >>>\n'
    mn_shell_environment_content "$runtime_home" "$syntax" profile
    printf '# <<< MirrorNeuron shell environment <<<\n'
  } >>"$temporary" || return 1
  # Leave an unchanged profile (including its inode) alone on reinstall.
  if [ -f "$profile" ] && cmp -s "$profile" "$temporary"; then return 0; fi
  mv -f "$temporary" "$profile" || return 1
)

function mn_write_shell_environment() {
  local runtime_home login_shell syntax="posix" profile login_profile updated="Y"
  local -a profiles=()
  mkdir -p "$INSTALL_DIR"
  runtime_home="$(cd "$INSTALL_DIR" && pwd)"
  mn_shell_environment_content "$runtime_home" posix env >"$INSTALL_DIR/env"
  export MN_HOME="$runtime_home"
  case ":$PATH:" in
  *":$runtime_home/bin:"*) ;;
  *) export PATH="$runtime_home/bin:$PATH" ;;
  esac
  MN_SHELL_PROFILE_RELOAD_REQUIRED="Y"
  MN_SHELL_PROFILE_PATH="$runtime_home/env"
  MN_SHELL_PROFILE_SYNTAX="posix"
  MN_SHELL_PROFILE_SOURCE_COMMAND="."
  login_shell="$(mn_login_shell)"
  case "$login_shell" in
  bash)
    # Bash reads only the first existing login file, plus .bashrc for
    # non-login terminals. Do not create .bash_profile over .profile.
    login_profile="$HOME/.bash_profile"
    for profile in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
      if [ -e "$profile" ] || [ -L "$profile" ]; then
        login_profile="$profile"
        break
      fi
    done
    profiles=("$HOME/.bashrc" "$login_profile")
    MN_SHELL_PROFILE_SOURCE_COMMAND="source"
    ;;
  zsh)
    profiles=("${ZDOTDIR:-$HOME}/.zshrc" "${ZDOTDIR:-$HOME}/.zprofile")
    MN_SHELL_PROFILE_SOURCE_COMMAND="source"
    ;;
  fish)
    syntax="fish"
    MN_SHELL_PROFILE_SYNTAX="fish"
    profiles=("${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/mirrorneuron.fish")
    mn_shell_environment_content "$runtime_home" fish env >"$INSTALL_DIR/env.fish"
    MN_SHELL_PROFILE_PATH="$runtime_home/env.fish"
    MN_SHELL_PROFILE_SOURCE_COMMAND="source"
    ;;
  sh | dash | ash | ksh | ksh93) profiles=("$HOME/.profile") ;;
  *)
    print_warning "Could not configure startup for shell '${login_shell:-unknown}'. Add MN_HOME and its bin directory to your shell profile."
    updated="N"
    ;;
  esac
  for profile in ${profiles[@]+"${profiles[@]}"}; do
    if ! mn_update_shell_profile "$profile" "$runtime_home" "$syntax"; then
      print_warning "Could not update shell profile: $profile. Check its permissions and rerun the installer."
      updated="N"
    fi
  done
  if [ "$updated" = "Y" ]; then
    print_step "Shell startup configured. New terminals can use the installed commands."
  fi
  if [ "$MN_INSTALL_VERBOSE" = "Y" ]; then
    printf '    For this terminal: %s %s\n' "$MN_SHELL_PROFILE_SOURCE_COMMAND" "$(mn_shell_quote "$MN_SHELL_PROFILE_PATH" "$syntax")" >&3
  fi
}

function mn_print_next_shell_command() {
  local command_text="$1"

  if [ "${MN_SHELL_PROFILE_RELOAD_REQUIRED:-N}" = "Y" ]; then
    printf 'Next: %s %s && %s\n' "${MN_SHELL_PROFILE_SOURCE_COMMAND:-source}" "$(mn_shell_quote "$MN_SHELL_PROFILE_PATH" "${MN_SHELL_PROFILE_SYNTAX:-posix}")" "$command_text" >&3
  else
    printf 'Next: %s\n' "$command_text" >&3
  fi
}

# Presentation only: report the resolved selections after interactive prompts.
function mn_print_install_summary() {
  local client="" components="Core, Runtime, SDK" services="" mode="Full" display_home="$INSTALL_DIR"
  # This is a display abbreviation; commands retain the fully quoted path.
  # shellcheck disable=SC2088
  case "$INSTALL_DIR" in
  "$HOME"/*) display_home="~/${INSTALL_DIR#"$HOME"/}" ;;
  esac
  [ "${INSTALL_CLI:-Y}" != "Y" ] || client="CLI"
  [ "${INSTALL_API:-Y}" != "Y" ] || client="${client:+$client, }API"
  [ "${INSTALL_WEB_UI:-N}" != "Y" ] || client="${client:+$client, }Web UI server"
  MN_INSTALL_CLIENT_COMPONENTS="${client:+$client, client support}"
  [ "${INSTALL_SKILLS:-N}" = "Y" ] && components="${components}, Skills"
  [ "${INSTALL_WEB_UI:-N}" = "Y" ] && services="${services}, Web UI"
  [ "${INSTALL_REDIS:-N}" = "Y" ] && services="${services}, Redis"
  [ "${INSTALL_CONTEXT_ENGINE:-N}" = "Y" ] && services="${services}, Membrane"
  case "${MN_SYNCTHING_ENABLED:-0}" in
  '' | 0 | [Ff][Aa][Ll][Ss][Ee] | [Nn][Oo] | [Nn] | [Oo][Ff][Ff] | [Dd][Ii][Ss][Aa][Bb][Ll][Ee][Dd]) ;;
  *) services="${services}, Syncthing" ;;
  esac
  MN_INSTALL_STAGE=0
  MN_INSTALL_STAGES=1
  if [ -n "$MN_INSTALL_CLIENT_COMPONENTS" ]; then
    MN_INSTALL_STAGES=$((MN_INSTALL_STAGES + 1))
  fi
  if [ "$MN_NO_RUNTIME" = "Y" ]; then
    mode="Client"
    components="$MN_INSTALL_CLIENT_COMPONENTS"
    services=""
  else
    MN_INSTALL_STAGES=$((MN_INSTALL_STAGES + 1))
    if [ "$MN_RUNTIME_ONLY" = "Y" ]; then mode="Runtime"; fi
    if [ -n "$MN_INSTALL_CLIENT_COMPONENTS" ]; then
      components="$MN_INSTALL_CLIENT_COMPONENTS, $components"
    fi
  fi
  printf '  %sMode%s     %s (%s)\n' "$DIM" "$RESET" "$mode" "$MN_INSTALL_SOURCE_LABEL" >&3
  printf '  %sHome%s     %s\n' "$DIM" "$RESET" "$display_home" >&3
  printf '  %sInstall%s  %s\n' "$DIM" "$RESET" "$components" >&3
  if [ -n "$services" ]; then
    printf '  %sServices%s %s\n' "$DIM" "$RESET" "${services#, }" >&3
  fi
  if [ "$MN_NO_RUNTIME" = "Y" ]; then
    printf '  %sStartup%s  Manual; no services started\n' "$DIM" "$RESET" >&3
  elif [ "$START_NOW" = "Y" ]; then
    MN_INSTALL_STAGES=$((MN_INSTALL_STAGES + 1))
    printf '  %sStartup%s  Automatic\n' "$DIM" "$RESET" >&3
  else
    printf '  %sStartup%s  Manual; no services started\n' "$DIM" "$RESET" >&3
  fi
  printf '\n' >&3
}

function mn_print_cli_verification_prompt() {
  [ "${INSTALL_CLI:-Y}" = "Y" ] || return 0

  print_detail "Command help: mn --help"
}

# The runtime owns interface selection. Report its advertised endpoint only
# after checking that Podman published Core on the same interface and port.
function mn_runtime_endpoint() {
  local publication
  publication="$(podman port mirror-neuron-core 50051/tcp)" || return 1
  "$1" - "$2" "$publication" <<'PY_ENDPOINT'
from ipaddress import ip_address
from pathlib import Path
import shlex
import sys

from mn_sdk.contracts.config.loaders import read_env_file
from mn_sdk.contracts.runtime.connection import DEFAULT_PORT, normalize_target, read_object

home = Path(sys.argv[1])
settings = read_env_file(home / "docker-compose.env")
grpc = read_object(home / "runtime-endpoints.json")["grpc"]
bind = settings.get("MN_GRPC_LAN_BIND_HOST", "")
if bind == "off":
    raise SystemExit(2)
if bind in ("", "auto"):
    bind = settings.get("MN_GRPC_LAN_DETECTED_HOST", "")
host = (settings.get("MN_NETWORK_ADVERTISE_HOST") or bind or grpc["host"]).strip("[]")
try:
    address = ip_address(host)
except ValueError:
    address = None
name = host.lower().rstrip(".")
if name in ("", "localhost", "localhost.localdomain") or name.endswith(".localhost") or (
    address and (address.is_loopback or address.is_unspecified or address.is_link_local or address.is_multicast)
):
    raise SystemExit(3 if bind else 2)
interface = ip_address(bind.strip("[]")) if bind else address
port = int(settings.get("MN_GRPC_ADVERTISE_PORT") or grpc["port"])
publication = sys.argv[2]
for line in publication.splitlines():
    value, _, number = line.strip().rpartition(":")
    try:
        listener = ip_address(value.strip("[]"))
    except ValueError:
        continue
    if number != str(port) or listener.is_loopback or listener.is_link_local or listener.is_multicast:
        continue
    if listener.is_unspecified:
        if interface is None or listener.version == interface.version:
            break
    elif listener == interface or (
        interface is None and str(listener) == settings.get("MN_GRPC_BIND_HOST", "").strip("[]")
    ):
        break
else:
    raise SystemExit(3)

host = normalize_target(f"[{host}]" if ":" in host else host, port).rsplit(":", 1)[0]
token = (home / "runtime.token").read_text(encoding="utf-8").strip()
if not token:
    raise SystemExit(1)
command = ["mn", "node", "add", host]
if port != DEFAULT_PORT:
    command.extend(["--grpc-port", str(port)])
command.extend(["--token", token])
print("  Connect to this runtime")
print(f"    {shlex.join(command)}")
PY_ENDPOINT
}

function mn_verify_runtime_listener() {
  local status=0
  local interpreter="$VENV_DIR/bin/python"
  if [ "${MN_INSTALL_MODE:-}" = binary ]; then interpreter=mn_binary_python; fi
  MN_INSTALL_CONNECT_COMMAND="$(mn_runtime_endpoint "$interpreter" "$INSTALL_DIR" 2>/dev/null)" || status=$?
  case "$status" in
  0) ;;
  2) print_warning "No LAN endpoint advertised. This runtime is available locally." ;;
  3)
    print_error "Core did not publish its advertised LAN address and port. Check podman port mirror-neuron-core 50051/tcp and the network settings in ${INSTALL_DIR}/docker-compose.env."
    return 1
    ;;
  *)
    print_error "Could not verify the Core LAN endpoint. Check podman port mirror-neuron-core 50051/tcp and the runtime configuration in ${INSTALL_DIR}."
    return 1
    ;;
  esac
}

function mn_print_install_complete() {
  printf '\n' >&3
  if [ "$MN_NO_RUNTIME" = "Y" ]; then
    print_success "OtterDesk client installed ($((SECONDS - MN_INSTALL_STARTED))s)."
    printf '  Blueprints run on your remote node.\n' >&3
    printf '  Optional local API: mn-api (foreground)\n' >&3
    print_detail "Local API bearer credential: ${INSTALL_DIR}/api.token"
    if [ -f "$INSTALL_DIR/client.json" ] && ! grep -q '"api_url"' "$INSTALL_DIR/client.json"; then
      mn_print_next_shell_command "mn node list"
    else
      mn_print_next_shell_command 'mn node add <HOST> --token <RUNTIME_NODE_TOKEN>'
    fi
  else
    if [ "$START_NOW" = "Y" ]; then
      print_success "OtterDesk installed; runtime running ($((SECONDS - MN_INSTALL_STARTED))s)."
    else
      print_success "OtterDesk installed ($((SECONDS - MN_INSTALL_STARTED))s)."
    fi
    if [ "${INSTALL_WEB_UI:-N}" = "Y" ] && [ "$START_NOW" = "Y" ]; then
      local web_ui_host web_ui_port
      web_ui_host="$(mn_read_env_value "$INSTALL_DIR/docker-compose.env" MN_WEB_UI_HOST)"
      web_ui_port="$(mn_read_env_value "$INSTALL_DIR/docker-compose.env" MN_WEB_UI_PORT)"
      printf '  Web UI: http://%s:%s\n' "${web_ui_host:-${MN_WEB_UI_HOST:-localhost}}" "${web_ui_port:-${MN_WEB_UI_PORT:-55173}}" >&3
    fi
    if [ "${INSTALL_CLI:-Y}" = "Y" ]; then
      if [ "$START_NOW" = "Y" ]; then
        mn_print_next_shell_command "mn node list"
      else
        mn_print_next_shell_command "mn runtime start"
      fi
    elif [ "$MN_INSTALL_ROLE" = "runtime" ]; then
      print_detail "Runtime credential: ${INSTALL_DIR}/runtime.token"
      if [ "$START_NOW" != "Y" ]; then
        mn_print_next_shell_command "mn-runtime start"
      fi
    fi
  fi
  mn_print_cli_verification_prompt
  if [ -n "$MN_INSTALL_CONNECT_COMMAND" ]; then
    printf '%s\n' "$MN_INSTALL_CONNECT_COMMAND" >&3
  fi
}

function runtime_compose() {
  "$VENV_DIR/bin/python" -m mn_sdk.containers.podman_compose --env-file "$RUNTIME_COMPOSE_ENV" -f "$RUNTIME_COMPOSE_FILE" "$@"
}

function mn_read_env_value() {
  local file="$1" key="$2"
  [ -f "$file" ] || return 0
  awk -F= -v key="$key" '$1 == key {print substr($0, index($0, "=") + 1); exit}' "$file"
}

function mn_restore_federation_settings() {
  local config="$1" key value
  [ -n "${MN_GRPC_LAN_BIND_HOST:-$(mn_read_env_value "$config" MN_GRPC_LAN_BIND_HOST)}" ] ||
    [ -n "$(mn_read_env_value "$config" MN_GRPC_LAN_DETECTED_HOST)" ] || return 0
  # Preserve the runtime's selected port and advertisements across reinstalls.
  # An explicit installer environment setting takes precedence.
  for key in MN_GRPC_LAN_BIND_HOST MN_GRPC_LAN_DETECTED_HOST MN_GRPC_ADVERTISE_PORT MN_NETWORK_ADVERTISE_HOST \
    MN_GRPC_PORT \
    MN_NATIVE_SDK_GRPC_ADVERTISE_HOST MN_LITELLM_ADVERTISE_HOST \
    MN_SYNCTHING_ADVERTISE_HOST MN_SYNCTHING_API_KEY; do
    if [ -z "${!key+x}" ]; then
      value="$(mn_read_env_value "$config" "$key")" || return
      [ -z "$value" ] || export "$key=$value"
    fi
  done
}

function mn_runtime_network_external() {
  local network_name="$1"
  # Compose templates and saved installations share these environment keys.
  local configured="${MN_DOCKER_NETWORK_EXTERNAL:-}"
  local labels compose_project compose_network

  if [ -n "$configured" ]; then
    printf '%s\n' "$configured"
    return 0
  fi

  if ! labels="$(podman network inspect -f '{{ index .Labels "com.docker.compose.project" }}|{{ index .Labels "com.docker.compose.network" }}' "$network_name" 2>/dev/null)"; then
    printf 'false\n'
    return 0
  fi

  compose_project="${labels%%|*}"
  compose_network="${labels#*|}"
  if [ "$compose_project" = "mirror-neuron" ] && [ "$compose_network" = "runtime" ]; then
    printf 'false\n'
  else
    print_warning "Podman network ${network_name} already exists outside this Compose project; reusing it as an external network."
    printf 'true\n'
  fi
}

function pull_context_engine_image() {
  local image
  image="$(mn_read_env_value "$RUNTIME_COMPOSE_ENV" "MN_MEMBRANE_ENGINE_IMAGE")"
  [ -n "$image" ] || image="$(mn_read_env_value "$RUNTIME_COMPOSE_ENV" "ENGINE_IMAGE")"
  [ -n "$image" ] || {
    print_error "Membrane context-engine image is not configured."
    return 1
  }
  case "$image" in
  us-central1-docker.pkg.dev/mirrorneuron-public-packages/*)
    if ! mn_pull_public_gar_image "$image"; then
      print_error "Could not pull the public Membrane image from Google Artifact Registry."
      return 1
    fi
    ;;
  *)
    runtime_compose pull membrane-context-engine
    ;;
  esac
}

function remove_stale_runtime_container() {
  local name="$1"
  local project

  if ! podman container inspect "$name" >/dev/null 2>&1; then
    return 0
  fi

  project="$(podman container inspect -f '{{ index .Config.Labels "com.docker.compose.project" }}' "$name" 2>/dev/null || true)"
  if [ "$project" = "mirror-neuron" ]; then
    return 0
  fi

  podman rm -f "$name" >/dev/null 2>&1 || true
}

function prepare_runtime_compose_sidecars() {
  remove_stale_runtime_container mirror-neuron-context-engine-model
  if [ "$INSTALL_REDIS" = "Y" ]; then
    remove_stale_runtime_container mirror-neuron-redis
  fi
  if [ "$INSTALL_CONTEXT_ENGINE" = "Y" ]; then
    remove_stale_runtime_container mirror-neuron-context-engine
    mn_prepare_membrane_image
  fi
}

function mn_runtime_port_settings() {
  local compose_env="$1" prefix
  local start_key end_key policy_key start end policy context_port artifact_port

  # The boot service gets its settings only from this file. A reinstall keeps the
  # saved ports, because the defaults can belong to another runtime on this host.
  context_port="${MN_CONTEXT_HOST_PORT:-$(mn_read_env_value "$compose_env" MN_CONTEXT_HOST_PORT)}" || return
  artifact_port="${MN_ARTIFACT_PORT:-$(mn_read_env_value "$compose_env" MN_ARTIFACT_PORT)}" || return
  printf 'MN_CONTEXT_HOST_PORT=%s\nMN_ARTIFACT_PORT=%s\n' "${context_port:-50052}" "${artifact_port:-55660}"

  # The runtime selects the default ranges at startup. Keep saved values and
  # their allocation policy when a reinstall regenerates the Compose env file.
  for prefix in MN_BLUEPRINT_WEB_UI_PORT MN_AUTO_PORT; do
    start_key="${prefix}_START"
    end_key="${prefix}_END"
    policy_key="${prefix}_RANGE_POLICY"
    start="${!start_key:-$(mn_read_env_value "$compose_env" "$start_key")}" || return
    end="${!end_key:-$(mn_read_env_value "$compose_env" "$end_key")}" || return
    if [ -n "${!start_key:-}${!end_key:-}" ]; then
      policy=fixed
    else
      policy="$(mn_read_env_value "$compose_env" "$policy_key")" || return
    fi
    printf '%s=%s\n' "$start_key" "$start" "$end_key" "$end" "$policy_key" "$policy"
  done

  # Empty values let the runtime select available Syncthing ports. A default
  # written here would be treated as an explicit pin, preventing that search.
  printf 'MN_SYNCTHING_GUI_PORT=%s\nMN_SYNCTHING_SYNC_PORT=%s\n' \
    "${MN_SYNCTHING_GUI_PORT:-}" "${MN_SYNCTHING_SYNC_PORT:-}"
}

function mn_run_runtime_start_command() {
  local log_dir="${TMPDIR:-/tmp}/mirror_neuron_install"
  local log_file="${log_dir}/runtime-start.$$.log"
  local status busy_port="" port_setting="" bind_error
  local bind_error_pattern='(failed to bind host port |Bind for |listen tcp[46]? )[^[:space:]]+:([0-9]+)(/tcp: address already in use| failed: port is already allocated|: bind: address already in use)'
  local syncthing_error_pattern='(MN_SYNCTHING_(GUI|SYNC)_PORT)=([0-9]+) is already in use[.]'

  # Never hide command output while leaving it attached to interactive input.
  # A future CLI prompt must be visible instead of appearing as an installer hang.
  if [ "$MN_INSTALL_VERBOSE" = "Y" ] || [ "${NON_INTERACTIVE:-N}" != "Y" ]; then
    if MN_DISABLE_UPDATE_CHECK=1 "$@"; then
      return 0
    else
      status=$?
    fi
  else
    mkdir -p "$log_dir"
    if MN_DISABLE_UPDATE_CHECK=1 MN_CLI_OUTPUT=plain "$@" </dev/null >"$log_file" 2>&1; then
      grep -E '(^|[[:space:]])(Warning:|warning:|× Error:|error:)' "$log_file" >&3 2>/dev/null || true
      rm -f "$log_file"
      return 0
    else
      status=$?
    fi
    print_warning "Runtime startup details: $log_file"
    bind_error="$(grep -m 1 -E "$bind_error_pattern|$syncthing_error_pattern" "$log_file" || true)"
    if [[ "$bind_error" =~ $syncthing_error_pattern ]]; then
      port_setting="${BASH_REMATCH[1]}"
      busy_port="${BASH_REMATCH[3]}"
    elif [[ "$bind_error" =~ $bind_error_pattern ]]; then
      busy_port="${BASH_REMATCH[2]}"
    fi
  fi

  if [ -n "$port_setting" ]; then
    print_error "Runtime startup failed. $port_setting=$busy_port is already in use. Set $port_setting to a free port, then retry mn-runtime start."
  elif [ -n "$busy_port" ]; then
    print_error "Runtime startup failed. Podman could not publish TCP port $busy_port because it is already in use. Free the port or change its mapping, then retry mn-runtime start."
  else
    print_error "Runtime startup failed. Resolve the reported error, then retry mn-runtime start."
  fi
  return "$status"
}

function mn_wac_matches() {
  local checksum
  [ -f "$1" ] || return 1
  if command -v shasum >/dev/null 2>&1; then
    checksum="$(shasum -a 256 "$1")" || return 1
  else
    checksum="$(sha256sum "$1")" || return 1
  fi
  [ "${checksum%% *}" = "$2" ]
}

function mn_install_wac() (
  local platform target digest binary="wac" staged
  platform="$(uname -s):$(uname -m)"
  case "$platform" in
  Darwin:arm64 | Darwin:aarch64)
    target=aarch64-apple-darwin
    digest=891af0e6d591481daed3a7c52a3dc20fd34cc326e6e955d4c8fd85c4b1835e3d
    ;;
  Darwin:x86_64)
    target=x86_64-apple-darwin
    digest=805ff57132b81dfcd1f25632e5928eac1d5a1e1a32dead48e73f108571da4e17
    ;;
  Linux:aarch64 | Linux:arm64)
    target=aarch64-unknown-linux-musl
    digest=80fe01c4cbf1e59526069d46f51a8a396be6f8df09ecc060d949181a317c08f5
    ;;
  Linux:x86_64)
    target=x86_64-unknown-linux-musl
    digest=7cd490edbd452221ef89e6750fc43eacc9b71b1242095eb577cb9a3bf0d3beda
    ;;
  MINGW*:x86_64 | MSYS*:x86_64 | CYGWIN*:x86_64 | MINGW*:aarch64 | MSYS*:aarch64 | CYGWIN*:aarch64 | MINGW*:arm64 | MSYS*:arm64 | CYGWIN*:arm64)
    target=x86_64-pc-windows-gnu
    digest=33d92a2a73db1f8de69538038e594a14cc8f9e6feb8138bf29fdaf2598d425d9
    binary=wac.exe
    ;;
  *)
    print_error "No WAC runtime binary is available for $platform."
    return 1
    ;;
  esac
  mkdir -p "$BIN_DIR"
  if mn_wac_matches "$BIN_DIR/$binary" "$digest"; then
    chmod 755 "$BIN_DIR/$binary"
    return
  fi
  staged="$(mktemp "$BIN_DIR/.wac.XXXXXX")"
  trap 'rm -f "$staged"' EXIT
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --connect-timeout 15 --max-time 180 \
    -o "$staged" "https://github.com/bytecodealliance/wac/releases/download/$MN_WAC_VERSION/wac-cli-$target" || return 1
  if ! mn_wac_matches "$staged" "$digest"; then
    print_error "WAC $MN_WAC_VERSION checksum verification failed for $target."
    return 1
  fi
  chmod 755 "$staged" && mv -f "$staged" "$BIN_DIR/$binary"
)

function mn_linux_worker_target() {
  case "$(uname -m)" in
  arm64 | aarch64) echo aarch64-unknown-linux-gnu ;;
  x86_64 | amd64) echo x86_64-unknown-linux-gnu ;;
  *)
    print_error "No mn-sdk worker release for $(uname -m)."
    return 1
    ;;
  esac
}

function mn_python_index_url() {
  if [ -n "${MN_PIP_INDEX_URL:-${MN_PYTHON_INDEX_URL:-}}" ]; then
    printf '%s\n' "${MN_PIP_INDEX_URL:-$MN_PYTHON_INDEX_URL}"
  elif [ -n "${MN_GAR_PROJECT:-}" ]; then
    printf 'https://%s-python.pkg.dev/%s/%s/simple/\n' \
      "${MN_GAR_LOCATION:-$MN_DEFAULT_PYTHON_GAR_LOCATION}" "$MN_GAR_PROJECT" \
      "${MN_GAR_REPOSITORY:-$MN_DEFAULT_PYTHON_GAR_REPOSITORY}"
  else
    printf '%s\n' "$MN_DEFAULT_PIP_INDEX_URL"
  fi
}

# Install the mn-sdk authoring wheel into $VENV_DIR and register the worker
# wheel, agent catalog and first-party providers. The native host binaries
# must already be in $VENV_DIR/bin.
function mn_install_sdk_environment() (
  local wheel=$1 motifs_root=$2 skills_root=$3 context=$4 local_connections=${5:-}
  local extras=source-providers wheel_root="$VENV_DIR/share/mn-sdk/wheels"
  set -e
  if [ "$context" = Y ]; then extras+=",context"; fi
  local -a index_args=(--index-url "$(mn_python_index_url)")
  index_args+=(--extra-index-url "${MN_PIP_EXTRA_INDEX_URL:-${MN_PYTHON_EXTRA_INDEX_URL:-https://pypi.org/simple}}")
  if [ -n "${MN_SDK_WHEELHOUSE:-}" ]; then index_args=(--no-index --find-links "$MN_SDK_WHEELHOUSE"); fi
  "$VENV_DIR/bin/python" -m pip install "${index_args[@]}" "${wheel}[${extras}]" || exit 1
  # Core's Python worker bridge installs this same wheel on the selected node.
  mkdir -p "$wheel_root" || exit 1
  install -m 644 "$wheel" "$wheel_root/${wheel##*/}" || exit 1
  printf '%s\n' "${wheel##*/}" >"$wheel_root/worker-wheel.tmp" || exit 1
  mv -f "$wheel_root/worker-wheel.tmp" "$wheel_root/worker-wheel" || exit 1
  # The motif catalog holds workflow motifs, handler components and runtime-node templates.
  local motifs="$VENV_DIR/share/mn-motifs" part
  rm -rf "$motifs.tmp" && mkdir -p "$motifs.tmp" || exit 1
  for part in index.json graphs components commands agents; do
    cp -R "$motifs_root/$part" "$motifs.tmp/" || exit 1
  done
  # Opening the catalog verifies every pinned template digest.
  "$VENV_DIR/bin/mn-sdk" agent "$motifs.tmp" mn-motifs.worker_python_native@1 >/dev/null || exit 1
  rm -rf "$motifs" && mv "$motifs.tmp" "$motifs" || exit 1
  if [ -n "$skills_root" ]; then
    "$VENV_DIR/bin/python" -m pip install --no-deps "$local_connections" || exit 1
    "$VENV_DIR/bin/python" -I -m mn_sdk.integrations.local_providers --skills "$skills_root" || exit 1
  fi
  "$VENV_DIR/bin/python" -I -c 'import mn_sdk; from mn_sdk.blueprints import compile_blueprint' || exit 1
  "$VENV_DIR/bin/python" -m pip check || exit 1
  "$VENV_DIR/bin/mn-runtime" --version >/dev/null
)

# Download one file of a GAR generic package and verify its published checksum.
# Usage: mn_gar_generic_file PACKAGE VERSION FILE DEST [quiet]
# Returns 1 when the file cannot be downloaded and 2 when its checksum fails.
function mn_gar_generic_file() {
  local package=$1 version=$2 file=$3 dest=$4 quiet=${5:-} base expected actual
  local project="${MN_GAR_PROJECT:-$MN_DEFAULT_CORE_GAR_PROJECT}" region="${MN_GAR_LOCATION:-$MN_DEFAULT_CORE_GAR_LOCATION}"
  local repo="${MN_GENERIC_GAR_REPOSITORY:-${MN_SDK_GAR_REPOSITORY:-mirrorneuron-binaries}}"
  base="https://artifactregistry.googleapis.com/download/v1/projects/$project/locations/$region/repositories/$repo/files/$package%3A$version%3A"
  if ! curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$base$file:download?alt=media" -o "$dest" 2>/dev/null ||
    ! curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$base$file.sha256:download?alt=media" -o "$dest.sha256" 2>/dev/null; then
    rm -f "$dest" "$dest.sha256"
    [ -n "$quiet" ] || print_error "Cannot download $package $version ($file) from GAR."
    return 1
  fi
  expected="$(awk 'NR == 1 {print $1}' "$dest.sha256")"
  if command -v shasum >/dev/null; then actual="$(shasum -a 256 "$dest")"; else actual="$(sha256sum "$dest")"; fi
  rm -f "$dest.sha256"
  if ! [[ "$expected" =~ ^[a-fA-F0-9]{64}$ ]] || [ "${actual%% *}" != "$expected" ]; then
    print_error "Invalid checksum for $package $version ($file)."
    return 2
  fi
}

# Download one file of the mn-sdk release and verify its published checksum.
function mn_sdk_release_file() {
  local file=$1 dest=$2 version=$3 base expected actual
  local project="${MN_GAR_PROJECT:-$MN_DEFAULT_CORE_GAR_PROJECT}" region="${MN_GAR_LOCATION:-$MN_DEFAULT_CORE_GAR_LOCATION}"
  local repo="${MN_SDK_GAR_REPOSITORY:-mirrorneuron-binaries}"
  base="https://artifactregistry.googleapis.com/download/v1/projects/$project/locations/$region/repositories/$repo/files/mn-sdk%3A$version%3A"
  if ! curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$base$file:download?alt=media" -o "$dest" ||
    ! curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$base$file.sha256:download?alt=media" -o "$dest.sha256"; then
    print_error "Cannot download mn-sdk $version ($file) from GAR."
    return 1
  fi
  expected="$(awk 'NR == 1 {print $1}' "$dest.sha256")"
  if command -v shasum >/dev/null; then actual="$(shasum -a 256 "$dest")"; else actual="$(sha256sum "$dest")"; fi
  rm -f "$dest.sha256"
  if ! [[ "$expected" =~ ^[a-fA-F0-9]{64}$ ]] || [ "${actual%% *}" != "$expected" ]; then
    print_error "Invalid checksum for mn-sdk $version ($file)."
    return 1
  fi
}

# Fetch the mn-sdk wheel for VERSION into DIR from the public pip index. pip
# checks the index's sha256 for the file. Releases before the wheel moved to the
# index still carry it in the mn-sdk generic package, so fall back to that.
function mn_fetch_sdk_wheel() {
  local version=$1 dir=$2 wheel python="${MN_SDK_FETCH_PYTHON:-$VENV_DIR/bin/python}"
  wheel="$dir/mn_sdk-${version#v}-py3-none-any.whl"
  if "$python" -m pip download --quiet --no-deps --only-binary=:all: --dest "$dir" \
    --index-url "$(mn_python_index_url)" \
    "mn-sdk==${version#v}" >/dev/null 2>&1 && [ -f "$wheel" ]; then
    printf '%s\n' "$wheel"
    return
  fi
  mn_sdk_release_file "${wheel##*/}" "$wheel" "$version" || return 1
  printf '%s\n' "$wheel"
}

# Fetch the mn-motifs catalog archive. Older installs pinned it inside mn-sdk.
function mn_fetch_motifs() {
  local version=$1 sdk_version=$2 dest=$3 status=0
  mn_gar_generic_file mn-motifs "$version" mn-motifs.tar.gz "$dest" quiet || status=$?
  case "$status" in
  0) return 0 ;;
  # Not published as its own package: the archive is still in the mn-sdk release.
  1) mn_sdk_release_file mn-motifs.tar.gz "$dest" "$sdk_version" ;;
  *) return 1 ;;
  esac
}

function mn_prepare_released_sdk() (
  local version=$1 context=$2 motifs_version=$3 stage=$4 target worker name wheel extras=source-providers
  set -e
  target="$(mn_client_target)" || exit 1
  worker="$(mn_linux_worker_target)" || exit 1
  mkdir -p "$stage/bin" "$stage/worker" "$stage/mn-motifs" "$stage/wheels" || exit 1
  for name in mn-sdk mn-runtime mn-native-sdk-grpc; do
    mn_sdk_release_file "$name-$target" "$stage/bin/$name" "$version" || exit 1
    chmod 755 "$stage/bin/$name" || exit 1
    "$stage/bin/$name" --version >/dev/null || exit 1
  done
  # Sandbox and container workers run the Linux CLI for this CPU.
  if [ "$worker" = "$target" ]; then
    cp "$stage/bin/mn-sdk" "$stage/worker/mn-sdk" || exit 1
  else
    mn_sdk_release_file "mn-sdk-$worker" "$stage/worker/mn-sdk" "$version" || exit 1
  fi
  chmod 755 "$stage/worker/mn-sdk" || exit 1
  MN_SDK_FETCH_PYTHON="$MN_PYTHON_BIN"
  wheel="$(mn_fetch_sdk_wheel "$version" "$stage")" || exit 1
  mn_fetch_motifs "v${motifs_version#v}" "$version" "$stage/mn-motifs.tar.gz" || exit 1
  tar -xzf "$stage/mn-motifs.tar.gz" -C "$stage/mn-motifs" || exit 1
  "$stage/bin/mn-sdk" agent "$stage/mn-motifs" mn-motifs.worker_python_native@1 >/dev/null || exit 1
  [ "$context" != Y ] || extras+=,context
  "$MN_PYTHON_BIN" -m pip wheel --only-binary=:all: --wheel-dir "$stage/wheels" \
    --index-url "$(mn_python_index_url)" \
    --extra-index-url "${MN_PIP_EXTRA_INDEX_URL:-${MN_PYTHON_EXTRA_INDEX_URL:-https://pypi.org/simple}}" \
    "${wheel}[${extras}]" || exit 1
)

function mn_install_released_sdk() (
  local version=$1 context=$2 motifs_version=${3:-$MN_DEFAULT_MOTIFS_VERSION} wheel
  stage="${MN_SDK_RELEASE_STAGE:-}"
  set -e
  if [ -z "$stage" ]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/mn-sdk-release.XXXXXXXX")" || exit 1
    trap 'rm -rf -- "$stage"' EXIT
    mn_prepare_released_sdk "$version" "$context" "$motifs_version" "$stage" || exit 1
  fi
  mkdir -p "$VENV_DIR/bin" "$VENV_DIR/share/mn-sdk/worker" || exit 1
  cp "$stage/bin/"* "$VENV_DIR/bin/" || exit 1
  cp "$stage/worker/mn-sdk" "$VENV_DIR/share/mn-sdk/worker/mn-sdk" || exit 1
  wheel="$stage/wheels/mn_sdk-${version#v}-py3-none-any.whl"
  MN_SDK_WHEELHOUSE="$stage/wheels"
  mn_install_sdk_environment "$wheel" "$stage/mn-motifs" "" "$context"
)

# Use the same released Linux base as Core. SDK environments are built at their
# final absolute locations so pip's generated entrypoints remain valid after
# activation, including in the Podman machine on macOS.
function mn_container_command() {
  local home=$1 image=$2 socket
  shift 2
  socket="$(mn_resolve_podman_socket)" || return 1
  podman run --rm --pull=never --interactive --security-opt label=disable \
    --volume "$home:$home:rw" --workdir "$home" \
    --user "${MN_SYNCTHING_UID:-0}:${MN_SYNCTHING_GID:-0}" \
    --volume "$socket:/run/podman/podman.sock" \
    --env "MN_HOME=$home" --env "HOME=$home" --env "PODMAN_HOST_SOCKET=$socket" \
    --env CONTAINER_HOST=unix:///run/podman/podman.sock \
    --env MN_PIP_INDEX_URL --env MN_PIP_EXTRA_INDEX_URL --env MN_GAR_PROJECT \
    --env MN_GAR_LOCATION --env MN_GAR_REPOSITORY --env MN_GENERIC_GAR_REPOSITORY \
    --env MN_SDK_GAR_REPOSITORY --env MN_WAC_VERSION --env PIP_CACHE_DIR \
    --env MN_DEFAULT_CORE_GAR_PROJECT --env MN_DEFAULT_CORE_GAR_LOCATION \
    --entrypoint /bin/bash "$image" -c '
      export PATH="$MN_HOME/sandbox-plugins/bin:$PATH"
      exec "$@"
    ' bash "$@"
}

function mn_prepare_container_sdk() (
  set -e
  local image=$1 generation=$2 stage=$3 target
  target="$(mn_client_target)" || exit 1
  mkdir -p "$stage" "$generation" || exit 1
  mn_sdk_release_file "mn-runtime-$target" "$stage/mn-runtime-host" "$SDK_INSTALL_VERSION" || exit 1
  chmod 755 "$stage/mn-runtime-host"
  "$stage/mn-runtime-host" --version >/dev/null || exit 1
  if ! "$stage/mn-runtime-host" prepare --help | grep -q -- '--container-sdk'; then
    print_error "SDK $SDK_INSTALL_VERSION does not support the Podman runtime. Select the matching released SDK version."
    exit 1
  fi
  # This value is intentionally exported only inside this subshell.
  # shellcheck disable=SC2030
  MN_PIP_INDEX_URL="$(mn_python_index_url)" || exit 1
  export MN_PIP_INDEX_URL MN_PIP_EXTRA_INDEX_URL
  export MN_GAR_PROJECT MN_GAR_LOCATION MN_GAR_REPOSITORY MN_WAC_VERSION
  export MN_GENERIC_GAR_REPOSITORY MN_SDK_GAR_REPOSITORY
  export MN_DEFAULT_CORE_GAR_PROJECT MN_DEFAULT_CORE_GAR_LOCATION
  {
    printf 'set -euo pipefail\nexec 3>&1\n'
    declare -f mn_client_target mn_linux_worker_target mn_python_index_url mn_sdk_release_file \
      mn_gar_generic_file mn_fetch_sdk_wheel mn_fetch_motifs mn_prepare_released_sdk \
      mn_install_released_sdk mn_install_sdk_environment mn_install_wac mn_wac_matches
    printf 'print_error() { printf "%%s\\n" "$*" >&2; }\n'
    cat <<'MN_CONTAINER_SDK'
VENV_DIR="$1/venv"
BIN_DIR="$VENV_DIR/bin"
MN_SDK_RELEASE_STAGE="$2"
MN_PYTHON_BIN="$(command -v python3)"
MN_DEFAULT_CORE_GAR_PROJECT="${MN_DEFAULT_CORE_GAR_PROJECT:-mirrorneuron-public-packages}"
MN_DEFAULT_CORE_GAR_LOCATION="${MN_DEFAULT_CORE_GAR_LOCATION:-us-central1}"
MN_DEFAULT_PIP_INDEX_URL=https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/
MN_DEFAULT_MOTIFS_VERSION="$5"
export PIP_NO_INPUT=1
"$MN_PYTHON_BIN" -c 'import sys; assert sys.version_info[:2] == (3, 12)'
mn_prepare_released_sdk "$3" "$4" "$5" "$MN_SDK_RELEASE_STAGE"
"$MN_PYTHON_BIN" -m venv "$VENV_DIR"
mn_install_released_sdk "$3" "$4" "$5"
mn_install_wac
MN_CONTAINER_SDK
  } | mn_container_command "$INSTALL_DIR" "$image" bash -s -- "$generation" "$stage" \
    "$SDK_INSTALL_VERSION" "$INSTALL_CONTEXT_ENGINE" "$MOTIFS_INSTALL_VERSION"
)

function mn_binary_python() {
  mn_container_command "$INSTALL_DIR" "$MN_BINARY_IMAGE" "$MN_BINARY_SDK_GENERATION/venv/bin/python" "$@"
}

# The quoted variables below belong to the generated launcher scripts.
# shellcheck disable=SC2016
function mn_install_container_runtime_launchers() {
  local stage=$1 name destination staged
  mkdir -p "$BIN_DIR"
  staged="$(mktemp "$BIN_DIR/.runtime-host.XXXXXXXX")" || return 1
  install -m 755 "$stage/mn-runtime-host" "$staged" && mv -f "$staged" "$BIN_DIR/mn-runtime-host" || return 1
  # The lifecycle command stays on the host for LAN detection, Podman machine
  # control and client surfaces. All SDK execution goes through Podman.
  for name in mn-runtime server.sh; do
    destination="$BIN_DIR/$name"
    [ "$name" != server.sh ] || destination="$INSTALL_DIR/server.sh"
    staged="$(mktemp "$(dirname "$destination")/.runtime-launcher.XXXXXXXX")" || return 1
    {
      printf '#!/usr/bin/env bash\nset -eu\nexport MN_HOME=%s\n' "$(mn_shell_quote "$INSTALL_DIR")"
      printf 'export PATH="$MN_HOME/bin:$PATH"\ncommand -v podman >/dev/null 2>&1 || export PATH="/opt/podman/bin:$PATH"\n'
      if [ "$name" = server.sh ]; then printf 'if [ "$#" -eq 0 ]; then set -- status; fi\n'; fi
      printf 'if [ "${MN_RUNTIME_CONTAINER:-}" = 1 ]; then exec "$MN_HOME/venv/bin/mn-runtime" "$@"; fi\n'
      printf 'exec "$MN_HOME/bin/mn-runtime-host" "$@"\n'
    } >"$staged"
    chmod 755 "$staged" && mv -f "$staged" "$destination" || return 1
  done
  for name in mn-sdk mn-runtime-python mn-runtime-container wac; do
    local executable=mn-sdk
    [ "$name" != mn-runtime-python ] || executable=python
    [ "$name" != mn-runtime-container ] || executable=mn-runtime
    [ "$name" != wac ] || executable=wac
    staged="$(mktemp "$BIN_DIR/.sdk-launcher.XXXXXXXX")" || return 1
    {
      printf '#!/usr/bin/env bash\nset -eu\nexport MN_HOME=%s\ncommand -v podman >/dev/null 2>&1 || export PATH="/opt/podman/bin:$PATH"\n' "$(mn_shell_quote "$INSTALL_DIR")"
      printf 'if [ "${MN_RUNTIME_CONTAINER:-}" = 1 ]; then exec "$MN_HOME/venv/bin/%s" "$@"; fi\n' "$executable"
      cat <<'MN_SDK_WRAPPER'
image=$(sed -n 's/^MN_RUNTIME_SDK_IMAGE=//p' "$MN_HOME/docker-compose.env" | head -n 1)
socket=$(podman info --format '{{.Host.RemoteSocket.Path}}')
socket=${socket#unix://}
if [ "$(podman container inspect --format '{{.State.Running}}' mirror-neuron-native-sdk-grpc 2>/dev/null || true)" = true ]; then
  owner=$(podman container inspect --format '{{ index .Config.Labels "io.mirrorneuron.runtime.home" }}' mirror-neuron-native-sdk-grpc)
  [ "$owner" = "$MN_HOME" ] || { echo 'SDK container belongs to another installation.' >&2; exit 1; }
MN_SDK_WRAPPER
      printf '  exec podman exec -i mirror-neuron-native-sdk-grpc "$MN_HOME/venv/bin/%s" "$@"\nfi\n' "$executable"
      cat <<'MN_SDK_WRAPPER'
network=$(sed -n 's/^MN_DOCKER_NETWORK_NAME=//p' "$MN_HOME/docker-compose.env" | head -n 1)
uid=$(sed -n 's/^MN_SYNCTHING_UID=//p' "$MN_HOME/docker-compose.env" | head -n 1)
gid=$(sed -n 's/^MN_SYNCTHING_GID=//p' "$MN_HOME/docker-compose.env" | head -n 1)
engine_gid=$(sed -n 's/^OPENSHELL_GATEWAY_DOCKER_GROUP=//p' "$MN_HOME/docker-compose.env" | head -n 1)
args=()
mounts=()
if podman network exists "$network"; then args+=(--network "$network"); fi
for key in MN_HOST_HOME_DIR MN_HOST_ARTIFACTS_DIR MN_HOST_BLOB_STORE_DIR MN_HOST_SHARED_STORAGE_ROOT MN_BLUEPRINT_PYTHON_ENVS_DIR MN_SKILLS_ROOT MN_WORKSPACE_ROOT MN_BLUEPRINT_LOCAL MN_BLUEPRINT_HOST_TOKEN_FILE MN_MOTIFS_ROOT; do
  path=$(sed -n "s/^$key=//p" "$MN_HOME/docker-compose.env" | head -n 1)
  case "$path" in
    "$MN_HOME" | "$MN_HOME"/*) ;;
    /*)
      for seen in ${mounts[@]+"${mounts[@]}"}; do [ "$seen" != "$path" ] || continue 2; done
      mode=rw
      case "$key" in MN_WORKSPACE_ROOT | MN_BLUEPRINT_LOCAL | MN_BLUEPRINT_HOST_TOKEN_FILE | MN_MOTIFS_ROOT) mode=ro ;; esac
      args+=(--volume "$path:$path:$mode")
      mounts+=("$path")
      ;;
  esac
done
exec podman run --rm --interactive --pull=never --security-opt label=disable ${args[@]+"${args[@]}"} \
  --volume "$MN_HOME:$MN_HOME:rw" --workdir "$MN_HOME" \
  --user "${uid:-0}:${gid:-0}" --group-add "${engine_gid:-0}" \
  --volume "$socket:/run/podman/podman.sock" --env "MN_HOME=$MN_HOME" --env "HOME=$MN_HOME" \
  --env-file "$MN_HOME/docker-compose.env" --env MN_RUNTIME_CONTAINER=1 \
  --env "MN_RUNTIME_BIN=$MN_HOME/venv/bin/mn-runtime" --env "MN_SDK_BIN=$MN_HOME/venv/bin/mn-sdk" \
  --env "MN_SDK_PYTHON=$MN_HOME/venv/bin/python" --env "MN_MOTIFS_ROOT=$MN_HOME/venv/share/mn-motifs" \
  --env "PODMAN_HOST_SOCKET=$socket" --env CONTAINER_HOST=unix:///run/podman/podman.sock \
  --env MN_GRPC_TARGET=mirror-neuron-core:50051 --env MN_CONTEXT_ADDR=membrane-context-engine:50052 \
  --env MN_LITELLM_GATEWAY_HOST_API_BASE=http://mn-litellm-proxy:4000/v1 \
  --entrypoint /bin/bash "$image" -c 'export PATH="$MN_HOME/sandbox-plugins/bin:$PATH"; exec "$@"' bash \
MN_SDK_WRAPPER
      printf '  "$MN_HOME/venv/bin/%s" "$@"\n' "$executable"
    } >"$staged"
    chmod 755 "$staged" && mv -f "$staged" "$BIN_DIR/$name" || return 1
  done
  MN_HOME="$INSTALL_DIR" "$BIN_DIR/mn-runtime" prepare --role "$MN_INSTALL_ROLE" --container-sdk
}

# Prepare replacements before stopping services. Backups remain at their
# original paths on rollback so Python entrypoint shebangs stay valid.
function mn_binary_begin_install() {
  MN_BINARY_BACKUP="$(mktemp -d "$INSTALL_DIR/.release-install.XXXXXXXX")" || return 1
  chmod 700 "$MN_BINARY_BACKUP"
  mkdir -p "$MN_BINARY_BACKUP/saved/bin" "$MN_BINARY_BACKUP/saved/package-index"
  MN_BINARY_ACTIVATED=N
  MN_BINARY_STOPPED=N
  MN_BINARY_WAS_RUNNING=N
  MN_BINARY_HAD_RUNTIME=N
  MN_BOOT_SERVICE_ADDED=""
  if [ -e "$VENV_DIR" ] || [ -L "$VENV_DIR" ]; then MN_BINARY_HAD_RUNTIME=Y; fi
  local item
  for item in bin/mn bin/mn-api bin/mn-client-support bin/mn-web-ui-server bin/mn-sdk bin/mn-runtime bin/mn-runtime-host bin/mn-runtime-python bin/mn-runtime-container bin/wac server.sh install_metadata.json docker-compose.yml docker-compose.env package-index/python-packages.toml client-current webui web-ui-source; do
    if [ -f "$INSTALL_DIR/$item" ] || [ -L "$INSTALL_DIR/$item" ]; then
      cp -pP "$INSTALL_DIR/$item" "$MN_BINARY_BACKUP/saved/$item" || return 1
    fi
  done
  if [ -f "$INSTALL_METADATA_FILE" ]; then cp -p "$INSTALL_METADATA_FILE" "$MN_BINARY_BACKUP/install_metadata.json"; fi
  MN_BINARY_OLD_IMAGE=""
  trap 'mn_binary_install_exit; mn_reset_release_lock' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

function mn_binary_install_exit() {
  local status=$? item
  [ -d "${MN_BINARY_BACKUP:-}" ] || return 0
  # A fresh client remains useful when Podman or release preflight is unavailable.
  if [ "$MN_BINARY_ACTIVATED" = N ] && [ "$MN_BINARY_HAD_RUNTIME" = N ] && [ ! -L "$MN_BINARY_BACKUP/saved/client-current" ]; then
    [ -z "${MN_BINARY_SDK_GENERATION:-}" ] || rm -rf "$MN_BINARY_SDK_GENERATION"
    rm -rf "$MN_BINARY_BACKUP"
    MN_BINARY_BACKUP=""
    return 0
  fi
  if [ "$status" -ne 0 ]; then
    if [ "$MN_BINARY_ACTIVATED" = Y ]; then
      # Before the stop, because systemd keeps restarting a service that failed.
      [ -z "${MN_BOOT_SERVICE_ADDED:-}" ] || mn_remove_boot_service "$MN_BOOT_SERVICE_ADDED"
      if [ -x "$INSTALL_DIR/bin/mn-runtime-host" ]; then
        MN_HOME="$INSTALL_DIR" "$INSTALL_DIR/bin/mn-runtime" stop >/dev/null 2>&1 || {
          print_error "Could not stop the replacement runtime. Recovery files: $MN_BINARY_BACKUP"
          return 1
        }
      fi
      rm -rf "$INSTALL_DIR/venv"
      if [ -e "$MN_BINARY_BACKUP/venv" ] || [ -L "$MN_BINARY_BACKUP/venv" ]; then
        mv "$MN_BINARY_BACKUP/venv" "$INSTALL_DIR/venv" || return 1
      fi
    fi
    for item in bin/mn bin/mn-api bin/mn-client-support bin/mn-web-ui-server bin/mn-sdk bin/mn-runtime bin/mn-runtime-host bin/mn-runtime-python bin/mn-runtime-container bin/wac server.sh install_metadata.json docker-compose.yml docker-compose.env package-index/python-packages.toml client-current webui web-ui-source; do
      if [ -f "$MN_BINARY_BACKUP/saved/$item" ] || [ -L "$MN_BINARY_BACKUP/saved/$item" ]; then
        rm -f "$INSTALL_DIR/$item"
        cp -pP "$MN_BINARY_BACKUP/saved/$item" "$INSTALL_DIR/$item" || return 1
      elif [ -f "$INSTALL_DIR/$item" ] || [ -L "$INSTALL_DIR/$item" ]; then
        rm -f "$INSTALL_DIR/$item" || return 1
      fi
    done
    if [ "$MN_BINARY_ACTIVATED" = Y ] && [ -n "$MN_BINARY_OLD_IMAGE" ]; then
      podman image tag "$MN_BINARY_OLD_IMAGE" mirror-neuron-core:latest || return 1
    fi
    print_warning "Restored the previous runtime files after installation failed."
    if [ "$MN_BINARY_STOPPED" = Y ] && [ "$MN_BINARY_WAS_RUNNING" = Y ]; then
      local old_runtime="$INSTALL_DIR/venv/bin/mn-runtime"
      [ ! -x "$INSTALL_DIR/bin/mn-runtime" ] || old_runtime="$INSTALL_DIR/bin/mn-runtime"
      MN_HOME="$INSTALL_DIR" "$old_runtime" start >/dev/null 2>&1 ||
        print_warning "Previous runtime could not restart. Next: run mn-runtime start."
    fi
    [ -z "${MN_BINARY_SDK_GENERATION:-}" ] || rm -rf "$MN_BINARY_SDK_GENERATION"
  elif [ -L "$MN_BINARY_BACKUP/venv" ]; then
    local previous_generation generation_name
    previous_generation="$(readlink "$MN_BINARY_BACKUP/venv")"
    case "$previous_generation" in
    runtime-releases/runtime.*/venv)
      generation_name="${previous_generation#runtime-releases/}"
      generation_name="${generation_name%/venv}"
      if [[ "$generation_name" =~ ^runtime\.[A-Za-z0-9]+$ ]]; then
        rm -rf "$INSTALL_DIR/runtime-releases/$generation_name"
      fi
      ;;
    esac
  fi
  rm -rf "$MN_BINARY_BACKUP"
  MN_BINARY_BACKUP=""
}

function mn_binary_activate_install() {
  local old_runtime="$INSTALL_DIR/venv/bin/mn-runtime"
  [ ! -x "$INSTALL_DIR/bin/mn-runtime-host" ] || old_runtime="$INSTALL_DIR/bin/mn-runtime"
  # Reconciliation needs the current Core and native SDK, before stop and
  # before moving their virtual environment into the rollback directory.
  mn_reconcile_native_resources_before_reinstall
  if [ -x "$old_runtime" ]; then
    if MN_HOME="$INSTALL_DIR" "$old_runtime" status --json >/dev/null 2>&1; then MN_BINARY_WAS_RUNNING=Y; fi
    MN_BINARY_STOPPED=Y
    MN_HOME="$INSTALL_DIR" "$old_runtime" stop || return 1
  elif compgen -G "$INSTALL_DIR/.pids/*.pid" >/dev/null; then
    print_error "Cannot stop owned host services without the installed mn-runtime. Repair that executable before reinstalling."
    return 1
  fi
  if [ -e "$VENV_DIR" ] || [ -L "$VENV_DIR" ]; then mv "$VENV_DIR" "$MN_BINARY_BACKUP/venv" || return 1; fi
  MN_BINARY_ACTIVATED=Y
  mn_stop_runtime_containers_for_reinstall
}

function mn_configure_installed_runtime() {
  print_step "Preparing WAC $MN_WAC_VERSION for WebAssembly blueprints"
  mn_install_wac || return 1
  export PATH="$BIN_DIR:$PATH"
  local client_command
  # Runtime lifecycle also looks for the selected client commands in the venv.
  for client_command in "$INSTALL_DIR"/client-current/bin/*; do
    [ -e "$client_command" ] || continue
    client_command="${client_command##*/}"
    ln -sfn "$BIN_DIR/$client_command" "$VENV_DIR/bin/$client_command"
  done
  MN_HOME="$INSTALL_DIR" "$VENV_DIR/bin/mn-runtime" prepare --role "$MN_INSTALL_ROLE" || return 1
  "$VENV_DIR/bin/python" - "$INSTALL_DIR" <<'PY_MN_SDK_LAUNCHER'
import os
from pathlib import Path
import shlex
import sys
import tempfile

home = Path(sys.argv[1]).resolve()
(home / "bin").mkdir(exist_ok=True)
for destination, binary in (("bin/mn-runtime", "mn-runtime"), ("server.sh", "mn-runtime"), ("bin/mn-sdk", "mn-sdk")):
    target = home / destination
    with tempfile.NamedTemporaryFile(mode="w", dir=target.parent, delete=False) as script:
        script.write("#!/usr/bin/env bash\nset -eu\nexport MN_HOME=" + shlex.quote(str(home))
                     + '\nexport PATH="$MN_HOME/bin:$PATH"\n'
                     + 'export MN_MOTIFS_ROOT="${MN_MOTIFS_ROOT:-$MN_HOME/venv/share/mn-motifs}"\n'
                     + 'exec "$MN_HOME/venv/bin/' + binary + '" "$@"\n')
    os.chmod(script.name, 0o700)
    os.replace(script.name, target)
PY_MN_SDK_LAUNCHER
  if [ "${START_NOW:-N}" = Y ] && [ "$(uname -s)" = Linux ] && [ -d /run/systemd/system ]; then
    # This overrides the runtime start function used after configuration.
    # shellcheck disable=SC2329
    function mn_start_installed_runtime() {
      mn_run_runtime_start_command "$VENV_DIR/bin/python" -m mn_sdk.host.boot_service --start "$INSTALL_DIR"
    }
  fi
  # Used indirectly by the runtime setup functions.
  # shellcheck disable=SC2329
  function runtime_compose() {
    MN_HOME="$INSTALL_DIR" "$VENV_DIR/bin/mn-runtime" compose -- "$@"
  }
}

function mn_begin_runtime_install() {
  mn_print_stage "Installing the execution runtime"
  if ! mn_prepare_runtime_podman; then
    print_error "Podman setup failed. Check the Podman output and rerun the installer."
    return 1
  fi
  mn_print_stage_result "Container engine" "Podman ready"
  mn_prepare_podman_gpus
  mn_check_native_sandbox
}

function mn_start_installed_runtime() {
  mn_run_runtime_start_command "$BIN_DIR/mn-runtime" start
}

# The unit that `mn-runtime boot-service` manages for this runtime home.
function mn_boot_service_unit() {
  local checksum
  if command -v shasum >/dev/null 2>&1; then
    checksum="$(printf '%s' "$INSTALL_DIR" | shasum -a 256)" || return 1
  else
    checksum="$(printf '%s' "$INSTALL_DIR" | sha256sum)" || return 1
  fi
  printf '%s/systemd/user/mirror-neuron-runtime-%s.service\n' "${XDG_CONFIG_HOME:-$HOME/.config}" "${checksum:0:16}"
}

function mn_start_boot_service() {
  local unit
  unit="$(mn_boot_service_unit)" || return 1
  # A rollback keeps a unit only if it was there before and still has a runtime to
  # start. An earlier failed install can leave one without a runtime.
  if [ ! -e "$unit" ] || [ ! -e "$MN_BINARY_BACKUP/saved/bin/mn-runtime" ]; then
    MN_BOOT_SERVICE_ADDED="$unit"
  fi
  mn_run_runtime_start_command "$BIN_DIR/mn-runtime" boot-service --start
}

function mn_remove_boot_service() {
  local unit="$1"
  [ -e "$unit" ] || return 0
  if systemctl --user disable --now "${unit##*/}" >/dev/null 2>&1 && rm -f "$unit"; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user reset-failed "${unit##*/}" >/dev/null 2>&1 || true
  else
    print_warning "Could not remove the runtime boot service. Next: run systemctl --user disable --now ${unit##*/}, then delete $unit."
  fi
}

function mn_finish_runtime_install() {
  if [ "$START_NOW" = "Y" ]; then
    if [ "$INSTALL_REDIS" = "Y" ] || [ "$INSTALL_CONTEXT_ENGINE" = "Y" ]; then
      prepare_runtime_compose_sidecars
    fi
  elif [ "$INSTALL_CONTEXT_ENGINE" = "Y" ]; then
    mn_prepare_membrane_image
  fi

  if [ -z "$MN_INSTALL_CLIENT_COMPONENTS" ]; then mn_write_shell_environment; fi
  mn_print_stage_result "Runtime installation" "Complete"
  if [ "$START_NOW" = "Y" ]; then
    mn_print_stage "Starting and verifying the runtime"
    if [ "$MN_INSTALL_MODE" = local ]; then
      "$BIN_DIR/mn-runtime" stop >/dev/null 2>&1 || true
    fi
    mn_start_installed_runtime || return 1
    mn_verify_runtime_listener || return 1
    mn_print_stage_result "Runtime verification" "Ready"
  else
    printf '  ○ %-22s Skipped (--no-start)\n' "Runtime verification" >&3
  fi
}

function mn_is_client_home() {
  [ -f "$1/install_metadata.json" ] && grep -Eq '"install_role"[[:space:]]*:[[:space:]]*"client"' "$1/install_metadata.json"
}

function mn_script_dir() {
  if [ -n "${MN_INSTALL_STREAM_NAME:-}" ]; then
    pwd
    return
  fi
  local source_path=""
  if [ "${BASH_SOURCE+x}" = "x" ]; then
    source_path="${BASH_SOURCE[0]:-}"
  fi
  source_path="${source_path:-$0}"

  case "$source_path" in
  "" | - | bash | sh | /dev/fd/* | /dev/stdin | /proc/self/fd/*)
    pwd
    ;;
  *)
    cd "$(dirname "$source_path")" && pwd
    ;;
  esac
}

function mn_prepare_membrane_image() {
  pull_context_engine_image
}

function mn_reset_error() {
  printf 'error: %s\n' "$1" >&3
}

function mn_reset_warning() {
  printf 'warning: %s\n' "$1" >&3
}

function mn_reset_resolve_home_or_exit() {
  local configured_home="${MN_HOME:-}"
  local parent_dir base_name resolved_parent resolved_home
  local resolved_user_home resolved_pwd script_dir workspace_dir

  if [ -z "$configured_home" ]; then
    mn_reset_error "MN_HOME is empty; refusing to reset an unresolved path."
    exit 1
  fi

  case "$configured_home" in
  /*) ;;
  *) configured_home="${PWD}/${configured_home}" ;;
  esac

  while [ "$configured_home" != "/" ] && [[ "$configured_home" == */ ]]; do
    configured_home="${configured_home%/}"
  done

  parent_dir="$(dirname "$configured_home")"
  base_name="$(basename "$configured_home")"
  if [ "$base_name" = "." ] || [ "$base_name" = ".." ] || [ ! -d "$parent_dir" ]; then
    mn_reset_error "Cannot safely resolve reset target: ${configured_home}"
    mn_reset_error "Set MN_HOME to an installation path whose parent directory exists."
    exit 1
  fi

  resolved_parent="$(cd "$parent_dir" && pwd -P)"
  resolved_home="${resolved_parent}/${base_name}"
  resolved_user_home="$(cd "$HOME" && pwd -P)"
  resolved_pwd="$(pwd -P)"

  if [ "$resolved_home" = "/" ] || [ "$resolved_home" = "$resolved_user_home" ]; then
    mn_reset_error "Refusing to reset protected path: ${resolved_home}"
    exit 1
  fi
  if [ "$resolved_home" = "$resolved_pwd" ]; then
    mn_reset_error "Refusing to reset the current working directory: ${resolved_home}"
    exit 1
  fi
  if [ -L "$resolved_home" ]; then
    mn_reset_error "Refusing to reset symlinked MN_HOME: ${resolved_home}"
    mn_reset_error "Set MN_HOME to the symlink target explicitly, then rerun with --reset."
    exit 1
  fi
  if [ -e "$resolved_home" ] && [ ! -d "$resolved_home" ]; then
    mn_reset_error "Reset target is not a directory: ${resolved_home}"
    exit 1
  fi

  script_dir="$(mn_script_dir)"
  if [ -d "$script_dir" ]; then
    script_dir="$(cd "$script_dir" && pwd -P)"
    workspace_dir="$(dirname "$script_dir")"
    if [ "$resolved_home" = "$script_dir" ] || [ "$resolved_home" = "$workspace_dir" ] ||
      [ "$resolved_home" = "$workspace_dir/mn-client-support" ]; then
      mn_reset_error "Refusing to reset a MirrorNeuron source directory: ${resolved_home}"
      exit 1
    fi
    if [ "$(dirname "$resolved_home")" = "$workspace_dir" ] &&
      { [ -d "${resolved_home}/.git" ] || [ -f "${resolved_home}/.git" ]; }; then
      mn_reset_error "Refusing to reset a source repository in the MirrorNeuron workspace: ${resolved_home}"
      exit 1
    fi
  fi

  MN_RESET_HOME="$resolved_home"
}

MN_RESET_CLEANUP_IMAGES=()

function mn_reset_add_cleanup_image() {
  local image="$1"
  local existing_image

  [ -n "$image" ] || return 0
  for existing_image in "${MN_RESET_CLEANUP_IMAGES[@]:-}"; do
    [ "$existing_image" = "$image" ] && return 0
  done
  MN_RESET_CLEANUP_IMAGES+=("$image")
}

function mn_reset_capture_cleanup_images() {
  local compose_env_file="$1"
  local project_name="$2"
  local container_name resource_id image redis_image

  # Prefer images that are already running this runtime. They are guaranteed
  # to be available locally and avoid pulling an image during a reset.
  for container_name in \
    mirror-neuron-redis \
    mn-litellm-proxy \
    mirror-neuron-core \
    mirror-neuron-syncthing \
    mirror-neuron-context-engine-model \
    mirror-neuron-context-engine \
    mirror-neuron-native-sdk-grpc; do
    image="$(podman container inspect --format '{{.Config.Image}}' "$container_name" 2>/dev/null || true)"
    mn_reset_add_cleanup_image "$image"
  done

  while IFS= read -r resource_id; do
    [ -n "$resource_id" ] || continue
    image="$(podman container inspect --format '{{.Config.Image}}' "$resource_id" 2>/dev/null || true)"
    mn_reset_add_cleanup_image "$image"
  done < <(podman ps -aq --filter "label=com.docker.compose.project=${project_name}" 2>/dev/null || true)

  # A prior reset may already have removed the containers while leaving
  # container-owned bind-mount files behind. Redis is part of the managed
  # runtime, and its locally cached image provides a small POSIX shell.
  redis_image="$(mn_read_env_value "$compose_env_file" "MN_REDIS_IMAGE")"
  redis_image="${redis_image:-$MN_DEFAULT_REDIS_IMAGE}"
  if podman image inspect "$redis_image" >/dev/null 2>&1; then
    mn_reset_add_cleanup_image "$redis_image"
  fi
}

# Both host and Podman cleanup expand the paths in the shell doing the removal.
# shellcheck disable=SC2016
MN_RESET_REMOVE_NON_MODEL_FILES='
  chmod u+rwx "$1" 2>/dev/null || true
  for path in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    case "${path##*/}" in models|model-runners) continue ;; esac
    if [ -d "$path" ] && [ ! -L "$path" ]; then
      chmod -R u+rwX "$path" 2>/dev/null || true
    fi
    rm -rf -- "$path"
  done'

function mn_reset_remove_home() {
  if [ "$MN_RESET_MODEL_POLICY" = preserve ]; then
    sh -ec "$MN_RESET_REMOVE_NON_MODEL_FILES" reset "$MN_RESET_HOME"
  else
    chmod -R u+rwX "$MN_RESET_HOME" 2>/dev/null || true
    rm -rf "$MN_RESET_HOME"
  fi
}

function mn_reset_remove_container_owned_files() {
  local cleanup_image
  # shellcheck disable=SC2016
  local cleanup_command='rm -rf "$1"/* "$1"/.[!.]* "$1"/..?*'
  if [ "$MN_RESET_MODEL_POLICY" = preserve ]; then
    cleanup_command="$MN_RESET_REMOVE_NON_MODEL_FILES"
  fi

  # MN_RESET_HOME was resolved and rejected if it is a symlink before this
  # function can run. Mount only that exact runtime directory, never its
  # parent or HOME, and use an image already available on the host.
  for cleanup_image in "${MN_RESET_CLEANUP_IMAGES[@]:-}"; do
    [ -n "$cleanup_image" ] || continue
    if mn_anonymous_podman run --pull=never --rm --user 0:0 \
      --volume "$MN_RESET_HOME:/mnt/mn-reset:rw" \
      --entrypoint /bin/sh \
      "$cleanup_image" -ec "$cleanup_command" reset /mnt/mn-reset >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

function mn_reset_confirm_or_exit() {
  mn_reset_warning "RESET PERMANENTLY DELETES MirrorNeuron runtime data in ${MN_RESET_HOME}."
  if [ -n "${VENV_DIR:-}" ]; then
    mn_reset_warning "The MirrorNeuron Python virtual environment at ${VENV_DIR} will also be removed."
  fi
  mn_reset_warning "MirrorNeuron runtime containers and all Redis data will be removed."
  if [ "$MN_RESET_MODEL_POLICY" = preserve ]; then
    mn_reset_warning "Downloaded models and their Podman cache volumes will be kept."
  else
    mn_reset_warning "Managed model files and Podman cache volumes will be removed."
  fi
  mn_reset_warning "This cannot be undone, and --yes does not bypass this confirmation."
  if ! mn_confirm_destructive_operation 'Type YES to reset MirrorNeuron and continue with a fresh install: '; then
    mn_reset_warning "Reset cancelled; no data was changed."
    exit 0
  fi
}

function mn_confirm_destructive_operation() {
  local confirmation=""
  printf '%s' "$1" >&3

  if [ -t 0 ]; then
    IFS= read -r confirmation || confirmation=""
  elif { exec 4</dev/tty; } 2>/dev/null; then
    IFS= read -r confirmation <&4 || confirmation=""
    exec 4<&-
  else
    IFS= read -r confirmation || confirmation=""
  fi

  [ "$confirmation" = YES ]
}

# Remove an installation's microservices, Docker workers and OpenShell gateway.
# OpenShell labels each worker with a path in the gateway's state.
function mn_remove_sandbox_containers() {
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

function mn_reset_podman_state_or_exit() {
  local compose_file="${MN_RESET_HOME}/docker-compose.yml"
  local compose_env_file="${MN_RESET_HOME}/docker-compose.env"
  local project_name=""
  local cleanup_failed="N"
  local resource_id redis_volume container_name
  local redis_container="mirror-neuron-redis"
  local redis_cli_script
  local -a compose_args=()

  if ! command -v podman >/dev/null 2>&1; then
    mn_reset_error "podman is required to clear Redis and MirrorNeuron runtime volumes."
    exit 1
  fi
  if ! podman info >/dev/null 2>&1; then
    mn_reset_error "Podman is not running; reset stopped before deleting ${MN_RESET_HOME}."
    printf 'Next: start Podman, then rerun install.sh --reset.\n' >&3
    exit 1
  fi

  project_name="$(mn_read_env_value "$compose_env_file" "COMPOSE_PROJECT_NAME")"
  project_name="${project_name:-mirror-neuron}"
  if ! [[ "$project_name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
    mn_reset_error "Invalid Compose project name in ${compose_env_file}: ${project_name}"
    exit 1
  fi

  mn_reset_capture_cleanup_images "$compose_env_file" "$project_name"

  printf '==> Clearing Redis and stopping the existing MirrorNeuron runtime\n' >&3
  # Container environment variables must expand inside the container.
  # shellcheck disable=SC2016
  redis_cli_script='if [ -n "${MN_REDIS_PASSWORD:-}" ]; then
  redis-cli --no-auth-warning -a "$MN_REDIS_PASSWORD" FLUSHALL
  redis-cli --no-auth-warning -a "$MN_REDIS_PASSWORD" MEMORY PURGE >/dev/null 2>&1 || true
else
  redis-cli FLUSHALL
  redis-cli MEMORY PURGE >/dev/null 2>&1 || true
fi'
  if podman ps --format '{{.Names}}' 2>/dev/null | grep -Fx "$redis_container" >/dev/null; then
    if podman exec -i "$redis_container" sh -c "$redis_cli_script" >/dev/null 2>&1; then
      printf '✓ Cleared all Redis databases.\n' >&3
    else
      mn_reset_warning "Redis FLUSHALL failed; removing its persistent Podman volume instead."
    fi
  fi

  # The gateway is on the runtime network, so it must go before the network.
  if ! mn_remove_sandbox_containers "$MN_RESET_HOME"; then
    cleanup_failed="Y"
  fi

  if [ -f "$compose_file" ]; then
    local python="$MN_RESET_HOME/venv/bin/python"
    if [ -x "$MN_RESET_HOME/bin/mn-runtime-host" ]; then
      if ! MN_HOME="$MN_RESET_HOME" "$MN_RESET_HOME/bin/mn-runtime" compose -- down --remove-orphans --volumes >/dev/null 2>&1; then
        mn_reset_warning "Compose teardown was incomplete; cleaning owned resources by project label."
      fi
    elif [ -x "$python" ]; then
      if [ -f "$compose_env_file" ]; then
        compose_args+=(--env-file "$compose_env_file")
      fi
      compose_args+=(-p "$project_name" -f "$compose_file")
      if ! "$python" -m mn_sdk.containers.podman_compose "${compose_args[@]}" down --remove-orphans --volumes >/dev/null 2>&1; then
        mn_reset_warning "Compose teardown was incomplete; cleaning owned resources by project label."
      fi
    fi
  fi

  while IFS= read -r resource_id; do
    [ -n "$resource_id" ] || continue
    if ! podman rm -f "$resource_id" >/dev/null 2>&1; then
      cleanup_failed="Y"
    fi
  done < <(podman ps -aq --filter "label=com.docker.compose.project=${project_name}" 2>/dev/null || true)

  for container_name in \
    mirror-neuron-core \
    mirror-neuron-redis \
    mirror-neuron-web-ui \
    mirror-neuron-syncthing \
    mirror-neuron-context-engine-model \
    mirror-neuron-context-engine \
    mirror-neuron-native-sdk-grpc \
    mn-litellm-proxy \
    openshell-cluster-openshell; do
    if podman container inspect "$container_name" >/dev/null 2>&1; then
      if ! podman rm -f "$container_name" >/dev/null 2>&1; then
        cleanup_failed="Y"
      fi
    fi
  done

  while IFS= read -r resource_id; do
    [ -n "$resource_id" ] || continue
    if ! podman volume rm -f "$resource_id" >/dev/null 2>&1; then
      cleanup_failed="Y"
    fi
  done < <(podman volume ls -q --filter "label=com.docker.compose.project=${project_name}" 2>/dev/null || true)

  redis_volume="${project_name}_redis-data"
  if podman volume inspect "$redis_volume" >/dev/null 2>&1; then
    if ! podman volume rm -f "$redis_volume" >/dev/null 2>&1; then
      cleanup_failed="Y"
    fi
  fi

  if [ "$cleanup_failed" = "Y" ]; then
    mn_reset_error "Could not remove all MirrorNeuron Podman containers or volumes."
    mn_reset_error "Reset stopped before deleting ${MN_RESET_HOME}."
    exit 1
  fi
  printf '✓ Removed MirrorNeuron Podman runtime and persistent Redis data.\n' >&3
}

function mn_reset_release_lock() {
  local lock_directory record
  if [ "${MN_RESET_OWNER_PID:-}" != "$$" ]; then return; fi
  for lock_directory in "${MN_RESET_LOCK:-}" "${MN_RUNTIME_LIFECYCLE_LOCK:-}"; do
    [ -n "$lock_directory" ] && [ -f "$lock_directory/owner" ] || continue
    record="$(cat "$lock_directory/owner")"
    case "$record" in
    "$$|"*)
      rm -f "$lock_directory/owner"
      rmdir "$lock_directory" 2>/dev/null || true
      ;;
    esac
  done
}

function mn_reset_acquire_lock_directory() {
  local lock_directory="$1"
  local owner_pid owner_started current_started
  if ! mkdir "$lock_directory" 2>/dev/null; then
    if [ ! -f "$lock_directory/owner" ] || [ -L "$lock_directory" ]; then
      mn_reset_error "Runtime reset lock is incomplete; inspect ${lock_directory} before retrying."
      exit 1
    fi
    IFS='|' read -r owner_pid owner_started <"$lock_directory/owner"
    case "$owner_pid" in '' | *[!0-9]*)
      mn_reset_error "Invalid runtime reset lock."
      exit 1
      ;;
    esac
    current_started="$(LC_ALL=C ps -p "$owner_pid" -o lstart= 2>/dev/null || true)"
    if { [ -n "$current_started" ] && [ "$current_started" = "$owner_started" ]; } ||
      { [ -z "$current_started" ] && kill -0 "$owner_pid" 2>/dev/null; }; then
      mn_reset_error "Another runtime start, install, or reset is in progress."
      exit 1
    fi
    rm -f "$lock_directory/owner"
    rmdir "$lock_directory" || exit 1
    mkdir "$lock_directory" || exit 1
  fi
  chmod 700 "$lock_directory"
  printf '%s|%s\n' "$$" "$(LC_ALL=C ps -p "$$" -o lstart= 2>/dev/null || true)" >"$lock_directory/owner"
}

function mn_reset_acquire_lock() {
  MN_RESET_LOCK="$(dirname "$MN_RESET_HOME")/.$(basename "$MN_RESET_HOME").reset.lock"
  MN_RUNTIME_LIFECYCLE_LOCK="$(dirname "$MN_RESET_HOME")/.$(basename "$MN_RESET_HOME").lifecycle.lock"
  mn_reset_acquire_lock_directory "$MN_RUNTIME_LIFECYCLE_LOCK"
  MN_RESET_OWNER_PID="$$"
  export MN_RESET_OWNER_PID MN_RESET_LOCK
  trap mn_reset_release_lock EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  mn_reset_acquire_lock_directory "$MN_RESET_LOCK"
}

function mn_reset_verify_container_home_or_exit() {
  if [ "${MN_INSTALL_MODE:-}" = binary ]; then
    local sources existing
    if sources="$(podman container inspect --format '{{range .Mounts}}{{if eq .Destination "'"${MN_CONTAINER_HOME_DIR:-/root/.mn}"'"}}{{println .Source}}{{end}}{{end}}' mirror-neuron-core 2>/dev/null)"; then
      if [ "$sources" != "$MN_RESET_HOME" ]; then
        mn_reset_error "The existing Core belongs to a different or unverified installation; reset stopped."
        exit 1
      fi
    else
      existing="$(podman ps -aq --filter 'name=^mirror-neuron-core$')" || exit 1
      if [ -n "$existing" ]; then
        mn_reset_error "Could not verify the existing Core container; reset stopped."
        exit 1
      fi
    fi
    return 0
  fi
  local reset_python
  reset_python="$(command -v python3 || command -v python || true)"
  if [ -z "$reset_python" ]; then
    mn_reset_error "Python is required to verify runtime ownership."
    exit 1
  fi
  if ! "$reset_python" - "$MN_RESET_HOME" <<'MN_RESET_CONTAINER_HOME'; then
import json
import os
from pathlib import Path
import subprocess
import sys

result = subprocess.run(["podman", "container", "inspect", "--format", "{{json .Mounts}}", "mirror-neuron-core"],
                        capture_output=True, text=True, timeout=10)
if result.returncode:
    existing = subprocess.run(["podman", "ps", "-aq", "--filter", "name=^mirror-neuron-core$"],
                              check=True, capture_output=True, text=True, timeout=10)
    if existing.stdout.strip():
        raise SystemExit("Could not verify the existing Core container; reset stopped.")
else:
    home = Path(sys.argv[1]).resolve()
    destination = os.environ.get("MN_CONTAINER_HOME_DIR", "/root/.mn")
    mounts = json.loads(result.stdout)
    homes = [Path(mount["Source"]).resolve() for mount in mounts if mount.get("Destination") == destination]
    if homes != [home]:
        raise SystemExit("The existing Core belongs to a different or unverified installation; reset stopped.")
MN_RESET_CONTAINER_HOME
    mn_reset_error "Runtime container ownership could not be verified; data was preserved."
    exit 1
  fi
}

function mn_reset_host_processes_or_exit() {
  local reset_python
  if [ "${MN_INSTALL_MODE:-}" = binary ]; then
    if [ -x "$MN_RESET_HOME/bin/mn-runtime-host" ]; then
      MN_HOME="$MN_RESET_HOME" "$MN_RESET_HOME/bin/mn-runtime" stop || exit 1
      return 0
    elif [ ! -d "$MN_RESET_HOME/venv" ]; then
      return 0
    fi
    # A legacy installation can still own processes on the Mac. Use its
    # existing interpreter for the migration, without probing system Python.
    reset_python="$MN_RESET_HOME/venv/bin/python"
  else
    reset_python="$(command -v python3 || command -v python || true)"
  fi
  if [ ! -x "$reset_python" ]; then
    mn_reset_error "Python is required to verify runtime host-process cleanup."
    exit 1
  fi
  if ! "$reset_python" - "$MN_RESET_HOME" "${1:-runtime}" <<'MN_RESET_PROCESSES'; then
import datetime
import json
import os
from pathlib import Path
import signal
import shlex
import subprocess
import sys
import time

home = Path(sys.argv[1]).resolve()
models_only = sys.argv[2:] == ["models"]
metadata = {}
helper_commands = {}
patterns = () if models_only else ("pids/*.pid", "runs/*/event_relay.json", "runs/*/pre_launch_process.json")
for pattern in patterns:
    for path in home.glob(pattern):
        try:
            if path.is_symlink() or path.stat().st_size > 65536:
                continue
            value = path.read_text().strip()
            record = {} if path.suffix == ".pid" else json.loads(value)
            if not isinstance(record, dict):
                continue
            pid = int(value if path.suffix == ".pid" else record.get("pid", 0))
            if pid > 1:
                metadata[pid] = path.stat().st_mtime
                command = record.get("command")
                if path.name == "pre_launch_process.json" and isinstance(command, list) and all(isinstance(part, str) for part in command):
                    helper_commands[pid] = command
        except (OSError, ValueError, TypeError):
            continue

modules = ("mn_sdk.blueprint_support.event_relay", "mn_sdk.rag.shared_service", "mn_sdk_rag.shared_service",
           "mn_runtime.host.watchdog", "mn_runtime.host.model_sync_monitor",
           "mn_runtime.host.storage_sync_monitor", "mn_runtime.native_service",
           # Same-home cleanup must also recognize pre-split installed services.
           "mn_cli.runtime.watchdog", "mn_cli.runtime.model_sync_monitor",
           "mn_cli.runtime.storage_sync_monitor", "mn_sdk.native_runtime_service")
executables = ("mn-api", "mn-native-sdk-grpc", "mn-web-ui-server", "model-runner", "llama-server")
if models_only:
    modules = ()
    executables = ("model-runner", "llama-server")

def processes():
    result = subprocess.run(["ps", "-axo", "pid=,uid=,stat=,lstart=,args="],
                            check=True, capture_output=True, text=True,
                            env={**os.environ, "LC_ALL": "C"}, timeout=5)
    matches = {}
    for line in result.stdout.splitlines():
        fields = line.split(None, 8)
        if len(fields) != 9:
            continue
        pid, uid = int(fields[0]), int(fields[1])
        if pid in (os.getpid(), os.getppid()) or uid != os.getuid() or "Z" in fields[2]:
            continue
        started = " ".join(fields[3:8])
        command = fields[8]
        try:
            arguments = shlex.split(command)
        except ValueError:
            continue
        known = any(value == "-m" and arguments[index + 1] in modules
                    for index, value in enumerate(arguments[:-1]))
        known = known or any(Path(value).name in executables for value in arguments[:2])
        expected = helper_commands.get(pid, [])
        parts = command.split(None, 1)
        recorded_helper = (len(expected) > 1 and len(parts) == 2 and
            Path(parts[0]).name == Path(expected[0]).name and parts[1] == " ".join(expected[1:]))
        known = known or recorded_helper
        if not known:
            continue
        scoped = str(home) + "/" in command
        if not scoped and pid in metadata:
            born = datetime.datetime.strptime(started, "%a %b %d %H:%M:%S %Y").timestamp()
            scoped = born <= metadata[pid] + 1
        if scoped:
            matches[pid] = (started, command)
    return matches

# Re-scan after stopping watchdogs, and verify birth identity immediately before
# every signal. A stale PID file never authorizes killing a replacement process.
deadline = time.monotonic() + 30
first_seen = {}
while True:
    remaining = processes()
    if not remaining:
        break
    now = time.monotonic()
    if now >= deadline:
        raise SystemExit("Runtime host processes did not stop; reset aborted before deleting data.")
    for pid, identity in sorted(remaining.items(), key=lambda item: "watchdog" not in item[1][1]):
        first_seen.setdefault((pid, identity), now)
        if processes().get(pid) != identity:
            continue
        try:
            os.kill(pid, signal.SIGKILL if now - first_seen[(pid, identity)] >= 2 else signal.SIGTERM)
        except ProcessLookupError:
            pass
    time.sleep(0.1)
MN_RESET_PROCESSES
    mn_reset_error "Owned runtime host-process cleanup failed; data was preserved."
    exit 1
  fi
}

function mn_reset_container_resources() {
  local project ids resource mounts source filter kind image model model_id labels owner
  project="$(mn_read_env_value "$MN_RESET_HOME/docker-compose.env" MN_DOCKER_WORKER_COMPOSE_PROJECT)"
  project="${project:-mirror-neuron-workers}"
  ids="$(podman ps -aq --filter "label=com.docker.compose.project=$project")" || return 1
  while IFS= read -r resource; do
    [ -n "$resource" ] || continue
    mounts="$(podman inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' "$resource")" || return 1
    while IFS= read -r source; do
      case "$source" in
      "$MN_RESET_HOME" | "$MN_RESET_HOME"/*)
        podman rm -f "$resource" || return 1
        break
        ;;
      esac
    done <<<"$mounts"
  done <<<"$ids"
  filter="label=io.mirrorneuron.model.home=$MN_RESET_HOME"
  ids="$(podman ps -aq --filter "$filter")" || return 1
  while IFS= read -r resource; do
    [ -z "$resource" ] || podman rm -f "$resource" || return 1
  done <<<"$ids"
  if [ "$MN_RESET_MODEL_POLICY" = clear ]; then
    ids="$(podman volume ls -q --filter "$filter")" || return 1
    while IFS= read -r resource; do
      [ -z "$resource" ] || podman volume rm "$resource" || return 1
    done <<<"$ids"
  fi
  [ -f "$MN_RESET_HOME/models/registry.json" ] || return 0
  image="$(mn_read_env_value "$MN_RESET_HOME/docker-compose.env" MN_RUNTIME_SDK_IMAGE)"
  image="${image:-mirror-neuron-core:latest}"
  # Inspect old registry records in the released Python environment. Podman
  # ownership checks and removals still happen against the selected host engine.
  ids="$(
    mn_container_command "$MN_RESET_HOME" "$image" python3 - "$MN_RESET_HOME/models/registry.json" <<'MN_MODEL_IDS'
import hashlib, json, sys
with open(sys.argv[1]) as source:
    for model_id, model in json.load(source).get("models", {}).items():
        if isinstance(model, dict) and model.get("kind") in {"docker", "dmr", "llama_cpp"}:
            if any(c in model_id for c in "|\r\n"):
                raise SystemExit("Invalid model ID in installation registry")
            print("mn-model-" + hashlib.sha256(model_id.encode()).hexdigest()[:20] + "|" + model_id)
MN_MODEL_IDS
  )" || return 1
  while IFS='|' read -r model model_id; do
    [ -n "$model" ] || continue
    for kind in container volume; do
      if [ "$kind" = volume ]; then
        [ "$MN_RESET_MODEL_POLICY" = clear ] || continue
        resource="$model-cache"
        labels='{{index .Labels "io.mirrorneuron.model.id"}}|{{index .Labels "io.mirrorneuron.model.home"}}'
      else
        resource="$model"
        labels='{{index .Config.Labels "io.mirrorneuron.model.id"}}|{{index .Config.Labels "io.mirrorneuron.model.home"}}'
      fi
      owner="$(podman "$kind" inspect --format "$labels" "$resource" 2>/dev/null)" || continue
      [ "${owner%%|*}" = "$model_id" ] || return 1
      case "${owner#*|}" in '' | '<no value>' | "$MN_RESET_HOME") ;; *) continue ;; esac
      if [ "$kind" = container ]; then podman rm -f "$resource" || return 1; else podman volume rm "$resource" || return 1; fi
    done
  done <<<"$ids"
}

function mn_reset_additional_podman_state_or_exit() {
  local reset_python
  if [ "${MN_INSTALL_MODE:-}" = binary ]; then
    mn_reset_container_resources || {
      mn_reset_error "Additional runtime Podman resources could not be cleared; data was preserved."
      exit 1
    }
    return 0
  fi
  reset_python="$(command -v python3 || command -v python)"
  if ! "$reset_python" - "$MN_RESET_HOME" "${1:-runtime}" "$MN_RESET_MODEL_POLICY" <<'MN_RESET_PODMAN_OWNERS'; then
import hashlib
import json
from pathlib import Path
import subprocess
import sys

home = Path(sys.argv[1]).resolve()
scope, model_policy = sys.argv[2:] or ("runtime", "clear")

def podman(*args):
    return subprocess.run(["podman", *args], check=True, capture_output=True, text=True, timeout=60).stdout.strip()

# Worker Compose uses a separate project. Bind mounts establish installation
# ownership even when its ledger was lost; a shared project label alone cannot.
if scope == "runtime":
    project = "mirror-neuron-workers"
    env = home / "docker-compose.env"
    if env.exists():
        for line in env.read_text().splitlines():
            if line.startswith("MN_DOCKER_WORKER_COMPOSE_PROJECT="):
                project = line.split("=", 1)[1]
    for container in podman("ps", "-aq", "--filter", f"label=com.docker.compose.project={project}").splitlines():
        mounts = json.loads(podman("inspect", "--format", "{{json .Mounts}}", container))
        if any(str(mount.get("Source", "")) == str(home) or
               str(mount.get("Source", "")).startswith(str(home) + "/") for mount in mounts):
            podman("rm", "-f", container)

# Clean also interrupted pulls that had not yet published a registry record.
home_filter = f"label=io.mirrorneuron.model.home={home}"
for container in podman("ps", "-aq", "--filter", home_filter).splitlines():
    podman("rm", "-f", container)
if model_policy == "clear":
    for volume in podman("volume", "ls", "-q", "--filter", home_filter).splitlines():
        podman("volume", "rm", volume)

# Podman models own labeled cache volumes outside MN_HOME. Only remove
# the exact model identities recorded by this installation, never shared images.
registry = home / "models/registry.json"
if registry.exists():
    models = json.loads(registry.read_text()).get("models", {})
    for model_id, model in models.items():
        if not isinstance(model, dict) or model.get("kind") not in {"docker", "dmr", "llama_cpp"}:
            continue
        digest = hashlib.sha256(model_id.encode()).hexdigest()[:20]
        container = f"mn-model-{digest}"
        resources = [("container", container)]
        if model_policy == "clear":
            resources.append(("volume", container + "-cache"))
        for kind, name in resources:
            found = subprocess.run(["podman", kind, "inspect", "--format", "{{json .Config.Labels}}" if kind == "container" else "{{json .Labels}}", name],
                                   capture_output=True, text=True, timeout=10)
            if found.returncode:
                continue
            labels = json.loads(found.stdout)
            if not isinstance(labels, dict) or labels.get("io.mirrorneuron.model.id") != model_id:
                raise SystemExit("Model resource ownership could not be verified; reset stopped.")
            if labels.get("io.mirrorneuron.model.home") not in (None, str(home)):
                continue
            podman("rm", "-f", name) if kind == "container" else podman("volume", "rm", name)
MN_RESET_PODMAN_OWNERS
    mn_reset_error "Additional runtime Podman resources could not be cleared; data was preserved."
    exit 1
  fi
}

function mn_reset_stop_native_models() {
  if compgen -G "$MN_RESET_HOME/models/llama.cpp/*/server.json" >/dev/null; then
    if [ -x "$MN_RESET_HOME/bin/mn-runtime-host" ]; then
      if [ "$(podman container inspect --format '{{.State.Running}}' mirror-neuron-native-sdk-grpc 2>/dev/null || true)" = true ]; then
        MN_HOME="$MN_RESET_HOME" "$MN_RESET_HOME/bin/mn-runtime-python" -m mn_sdk.models.native_llama stop-all
      fi
    elif [ -x "$MN_RESET_HOME/venv/bin/python" ]; then
      MN_HOME="$MN_RESET_HOME" "$MN_RESET_HOME/venv/bin/python" -m mn_sdk.models.native_llama stop-all
    fi
  fi
}

function mn_reset_install_state() {
  local host_remove_error

  mn_reset_resolve_home_or_exit
  mn_reset_confirm_or_exit
  printf '==> Checking reset prerequisites\n' >&3
  mn_reset_acquire_lock
  mn_preflight_reset || exit 1
  printf '==> Checking Podman before reset (connection checks: up to 5s each)\n' >&3
  if ! mn_ensure_podman_for_install; then
    mn_reset_error "Podman setup failed. Reset stopped before host cleanup."
    exit 1
  fi
  printf '==> Verifying the existing runtime before cleanup\n' >&3
  mn_reset_verify_container_home_or_exit
  mn_reset_stop_native_models || exit 1
  mn_reset_host_processes_or_exit
  mn_reset_additional_podman_state_or_exit
  mn_reset_podman_state_or_exit
  # An inherited environment from a previous sourced installation must not
  # restore its credentials, identity, endpoints, or old storage roots.
  unset MN_NODE_NAME MN_CLUSTER_NODES MN_GRPC_AUTH_TOKEN MN_GRPC_ADMIN_TOKEN
  unset MN_GRPC_AUTH_TOKEN_FILE MN_GRPC_ADMIN_TOKEN_FILE MN_API_TOKEN
  unset MN_COOKIE MN_NETWORK_JOIN_TOKEN MN_CONTEXT_AUTH_TOKEN MN_REDIS_PASSWORD MN_REDIS_URL
  unset MN_RUNS_ROOT MN_SHARED_STORAGE_ROOT MN_HOST_SHARED_STORAGE_ROOT
  unset MN_RUNTIME_SHARED_STORAGE_ROOT MN_CONTAINER_SHARED_STORAGE_ROOT MN_BUNDLE_CACHE_DIR

  if [ -n "${VENV_DIR:-}" ] && { [ -e "$VENV_DIR" ] || [ -L "$VENV_DIR" ]; }; then
    printf '==> Clearing MirrorNeuron Python virtual environment\n' >&3
    mn_remove_path_or_exit "$VENV_DIR" "MirrorNeuron Python virtual environment"
  fi

  printf '==> Recreating MirrorNeuron runtime data directory\n' >&3
  if [ -d "$MN_RESET_HOME" ]; then
    # Podman can remove entries the host user cannot delete from the bind mount.
    if ! host_remove_error="$(mn_reset_remove_home 2>&1)"; then
      print_detail "Removing the remaining runtime files through Podman."
      if ! mn_reset_remove_container_owned_files; then
        if [ -n "$host_remove_error" ]; then
          printf '%s\n' "$host_remove_error" >&2
        fi
        mn_reset_error "Could not remove MirrorNeuron runtime data: ${MN_RESET_HOME}"
        mn_reset_error "Podman could not clean the remaining runtime files. Verify Podman access, then repair ownership and rerun --reset."
        exit 1
      fi
      if ! mn_reset_remove_home; then
        mn_reset_error "Could not remove MirrorNeuron runtime data after Podman cleanup: ${MN_RESET_HOME}"
        exit 1
      fi
    fi
  fi
  if ! mkdir -p "$MN_RESET_HOME"; then
    mn_reset_error "Could not recreate MirrorNeuron runtime data directory: ${MN_RESET_HOME}"
    exit 1
  fi
  chmod u+rwx "$MN_RESET_HOME" 2>/dev/null || true
  export MN_HOME="$MN_RESET_HOME"
  printf '✓ Reset MirrorNeuron runtime data. Continuing with a fresh install.\n' >&3
}

function mn_reset_drop_conflicting_install_args() {
  local arg
  local -a filtered_args=()

  # Bash 3.2 treats empty arrays as unset with nounset. Preserve zero arguments.

  for arg in ${MN_INSTALL_ARGS[@]+"${MN_INSTALL_ARGS[@]}"}; do
    if [ "$arg" = "--no-reinstall" ]; then
      mn_reset_warning "Ignoring --no-reinstall because --reset requires a fresh installation."
    else
      filtered_args+=("$arg")
    fi
  done
  MN_INSTALL_ARGS=(${filtered_args[@]+"${filtered_args[@]}"})
}

function mn_github_raw_asset_url() {
  local relative_path="$1"
  local repo="${MN_DEPLOY_ASSET_REPO:-MirrorNeuronLab/mn-deploy}"
  local ref="${MN_DEPLOY_ASSET_REF:-main}"
  local base_url="${MN_DEPLOY_RAW_BASE_URL:-https://raw.githubusercontent.com/${repo}/${ref}}"
  printf '%s/%s' "${base_url%/}" "$relative_path"
}

function mn_download_public_repo_asset() {
  local relative_path="$1"
  local target="$2"
  local description="$3"
  local url

  url="$(mn_github_raw_asset_url "$relative_path")"
  mkdir -p "$(dirname "$target")"
  if ! curl_github -fsSL "$url" -o "$target"; then
    print_error "Could not download ${description} from ${url}."
    exit 1
  fi
}

function mn_runtime_compose_template_is_valid() {
  local template="$1"
  [ -f "$template" ] &&
    grep -q '^name: mirror-neuron$' "$template" &&
    grep -q 'mirror-neuron-core' "$template" || return 1
}

function mn_ensure_runtime_compose_template_file() {
  local support_asset_path

  if mn_runtime_compose_template_is_valid "$RUNTIME_COMPOSE_TEMPLATE"; then
    return 0
  fi

  support_asset_path="$(mn_install_support_asset_path "docker-compose.yml")"
  RUNTIME_COMPOSE_TEMPLATE="${TMPDIR:-/tmp}/mirror_neuron_install/docker-compose.yml"
  mn_download_public_repo_asset "$support_asset_path" "$RUNTIME_COMPOSE_TEMPLATE" "MirrorNeuron runtime Compose template"
  if ! mn_runtime_compose_template_is_valid "$RUNTIME_COMPOSE_TEMPLATE"; then
    print_error "Downloaded MirrorNeuron runtime Compose template is invalid: $RUNTIME_COMPOSE_TEMPLATE"
    exit 1
  fi
}

function mn_write_runtime_compose_file() {
  RUNTIME_COMPOSE_TEMPLATE="$1"
  local target="$2"
  mn_ensure_runtime_compose_template_file
  mkdir -p "$(dirname "$target")"
  cp "$RUNTIME_COMPOSE_TEMPLATE" "$target"
  rm -f "$(dirname "$target")/docker-compose.models.yml"
}

function mn_stop_runtime_containers_for_reinstall() {
  local container_ids container_id kind resource_kind
  local runtime_ids=()

  if ! command -v podman >/dev/null 2>&1; then
    return 0
  fi

  container_ids="$(podman ps -aq --filter "label=com.docker.compose.project=mirror-neuron" 2>/dev/null || true)"
  if [ -z "$container_ids" ]; then
    return 0
  fi

  while IFS= read -r container_id; do
    [ -n "$container_id" ] || continue
    kind="$(podman inspect -f '{{ index .Config.Labels "mirror-neuron.kind" }}' "$container_id" 2>/dev/null || true)"
    resource_kind="$(podman inspect -f '{{ index .Config.Labels "mirror-neuron.resource-kind" }}' "$container_id" 2>/dev/null || true)"
    if [ "$kind" = "docker_worker" ] || [ "$resource_kind" = "docker-worker" ]; then
      print_detail "Preserving job-owned DockerWorker container ${container_id} during reinstall."
      continue
    fi
    runtime_ids+=("$container_id")
  done <<<"$container_ids"

  if [ "${#runtime_ids[@]}" -eq 0 ]; then
    return 0
  fi

  print_step "Stopping existing MirrorNeuron runtime"
  if ! podman rm -f "${runtime_ids[@]}" >/dev/null 2>&1; then
    print_error "Could not stop existing MirrorNeuron runtime containers."
    print_error "Stop them with: podman rm -f ${runtime_ids[*]}"
    exit 1
  fi
}

function mn_reconcile_native_resources_before_reinstall() {
  local cleanup_cli=""

  if [ -x "$BIN_DIR/mn-runtime-host" ]; then
    print_step "Reconciling confirmed native-resource orphans"
    if ! "$BIN_DIR/mn-runtime" cleanup --yes >/dev/null 2>&1; then
      print_warning "Native-resource reconciliation was unavailable or inconclusive; preserving resources and cleanup evidence."
    fi
    return 0
  fi
  if [ -x "$BIN_DIR/mn" ]; then
    cleanup_cli="$BIN_DIR/mn"
  elif [ -x "$VENV_DIR/bin/mn" ]; then
    cleanup_cli="$VENV_DIR/bin/mn"
  fi
  [ -n "$cleanup_cli" ] || return 0

  print_step "Reconciling confirmed native-resource orphans"
  if ! "$cleanup_cli" runtime cleanup --yes >/dev/null 2>&1; then
    print_warning "Native-resource reconciliation was unavailable or inconclusive; preserving resources and cleanup evidence."
  fi
}

function mn_remove_path_or_exit() {
  local path="$1"
  local description="$2"

  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    return 0
  fi

  if [ -d "$path" ] && [ ! -L "$path" ]; then
    chmod -R u+rwX "$path" 2>/dev/null || true
    if rm -rf "$path"; then
      return 0
    fi
  elif rm -f "$path"; then
    return 0
  fi

  print_error "Could not remove ${description}: ${path}"
  print_error "The path may still be mounted by Podman or owned by another user."
  print_error "Stop MirrorNeuron containers, repair ownership, and rerun the installer:"
  print_error "  podman rm -f \$(podman ps -aq --filter label=com.docker.compose.project=mirror-neuron)"
  print_error "  sudo chown -R $(id -u):$(id -g) \"${path}\""
  exit 1
}

function mn_remove_existing_install_paths() {
  mn_reconcile_native_resources_before_reinstall
  mn_stop_runtime_containers_for_reinstall
  # Durable state and the newly installed client commands stay in place.
  mn_remove_path_or_exit "$VENV_DIR" "MirrorNeuron Python virtual environment"
  if [ "$INSTALL_CLI" != "Y" ]; then mn_remove_path_or_exit "$BIN_DIR/mn" "MirrorNeuron CLI executable"; fi
  if [ "$INSTALL_API" != "Y" ]; then mn_remove_path_or_exit "$BIN_DIR/mn-api" "MirrorNeuron API executable"; fi
}

function mn_python_package_index_is_valid() {
  local index_file="$1"
  [ -f "$index_file" ] && grep -q '^\[\[packages\]\]' "$index_file"
}

function mn_ensure_python_package_index_file() {
  local support_asset_path

  if mn_python_package_index_is_valid "$PACKAGE_INDEX_FILE"; then
    return 0
  fi

  if [ -n "${MN_PACKAGE_INDEX_FILE:-}" ]; then
    print_error "MirrorNeuron Python package index is required but was not found at $PACKAGE_INDEX_FILE."
    exit 1
  fi

  support_asset_path="$(mn_install_support_asset_path "package-index/python-packages.toml")"
  PACKAGE_INDEX_FILE="${TMPDIR:-/tmp}/mirror_neuron_install/python-packages.toml"
  mn_download_public_repo_asset "$support_asset_path" "$PACKAGE_INDEX_FILE" "MirrorNeuron Python package index"
  if ! mn_python_package_index_is_valid "$PACKAGE_INDEX_FILE"; then
    print_error "Downloaded MirrorNeuron Python package index is invalid: $PACKAGE_INDEX_FILE"
    exit 1
  fi
}

# The SDK starts the gateway of this node's Docker workers on first use.
function mn_openshell_plugin_env() {
  cat <<EOF
OPENSHELL_GATEWAY_PORT=${OPENSHELL_GATEWAY_PORT:-58080}
MN_OPENSHELL_MODE=${MN_OPENSHELL_MODE}
OPENSHELL_GATEWAY_DOCKER_GROUP=${OPENSHELL_GATEWAY_DOCKER_GROUP}
EOF
}

# A PATH entry can belong to the runtime venv being replaced. Resolve its base
# interpreter and symlinks while it still exists; never build from a moved venv.
function mn_base_python_executable() {
  "$1" -c 'import os, sys
base = os.path.realpath(sys._base_executable)
venv = os.path.realpath(sys.argv[1])
if not os.path.isabs(base) or not os.access(base, os.X_OK) or os.path.commonpath([base, venv]) == venv:
    raise SystemExit(1)
print(base)' "$VENV_DIR"
}

function mn_client_target() {
  case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) echo aarch64-apple-darwin ;;
  Darwin/x86_64) echo x86_64-apple-darwin ;;
  Linux/aarch64 | Linux/arm64) echo aarch64-unknown-linux-gnu ;;
  Linux/x86_64) echo x86_64-unknown-linux-gnu ;;
  *)
    print_error "No native client release for this platform. Use install_dev.sh to build it."
    return 1
    ;;
  esac
}

function mn_client_asset() {
  local command="$1" tag="$2" dest="$3" target="$4" asset="$1-$4" checksum actual
  mn_validate_version_tag_or_exit "$tag"
  if [ -z "${MN_CLIENT_DIST_DIR:-}" ]; then
    # Native client assets are published only to GAR; mn_gar_generic_file verifies the checksum.
    mn_gar_generic_file "$command" "$tag" "$asset" "$dest" || return 1
    chmod 755 "$dest"
    return
  fi
  cp "$MN_CLIENT_DIST_DIR/$asset" "$dest" && cp "$MN_CLIENT_DIST_DIR/$asset.sha256" "$dest.sha256" || return 1
  checksum="$(awk 'NR == 1 {print $1}' "$dest.sha256")"
  if command -v shasum >/dev/null; then actual="$(shasum -a 256 "$dest")"; else actual="$(sha256sum "$dest")"; fi
  if ! [[ "$checksum" =~ ^[a-fA-F0-9]{64}$ ]] || [ "${actual%% *}" != "$checksum" ]; then
    print_error "Invalid checksum for $asset."
    return 1
  fi
  rm -f "$dest.sha256"
  chmod 755 "$dest"
}

# Stock Wasmtime is the only execution engine required by a release client.
function mn_client_engine() {
  local stage="$1" engine platform digest archive actual version=51.0.0
  engine="${MN_WASMTIME_BIN:-$(command -v wasmtime || true)}"
  if [ -z "$engine" ]; then engine="$INSTALL_DIR/client-current/bin/wasmtime"; fi
  if [ -x "$engine" ] && "$engine" --version | awk '$1 == "wasmtime" { split($2,v,"."); ok=v[1]+0 >= 51 } END{ exit !ok }'; then
    cp "$engine" "$stage/bin/wasmtime"
    return
  fi
  case "$(uname -s)/$(uname -m)" in
  Darwin/arm64)
    platform=aarch64-macos
    digest=61dd882b44bcf854b301518781f407b9f6db4c6bd157a55f8f44b1f1357f93dc
    ;;
  Darwin/x86_64)
    platform=x86_64-macos
    digest=51767ef35ea3c2653205c09892f174b75e507cf8ffccfcba00ed557832f0e72d
    ;;
  Linux/aarch64 | Linux/arm64)
    platform=aarch64-linux
    digest=a263f34aefad1b24ba4d9ca635ddfea415f4acfe3f3f1bb6d4525c34fc6a7397
    ;;
  Linux/x86_64)
    platform=x86_64-linux
    digest=a18020674fac4107f329bc9ed720ea9c88e4b30a61e8a527787bcce051123d32
    ;;
  *)
    print_error "Install Wasmtime for this host and rerun."
    return 1
    ;;
  esac
  archive="wasmtime-v$version-$platform"
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "https://github.com/bytecodealliance/wasmtime/releases/download/v$version/$archive.tar.xz" -o "$stage/engine.tar.xz" || return 1
  if command -v shasum >/dev/null; then actual=$(shasum -a 256 "$stage/engine.tar.xz"); else actual=$(sha256sum "$stage/engine.tar.xz"); fi
  if [ "${actual%% *}" != "$digest" ]; then
    print_error "Wasmtime archive failed checksum verification."
    return 1
  fi
  tar -xJf "$stage/engine.tar.xz" -C "$stage" "$archive/wasmtime" && mv "$stage/$archive/wasmtime" "$stage/bin/wasmtime"
}

function mn_client_wasm_asset() {
  local name="$1" package="$2" version="$3" dest="$4" file url actual expected
  local project="${MN_GAR_PROJECT:-$MN_DEFAULT_CORE_GAR_PROJECT}" region="${MN_GAR_LOCATION:-$MN_DEFAULT_CORE_GAR_LOCATION}"
  local repo="${MN_CLIENT_GAR_REPOSITORY:-mirrorneuron-binaries}"
  mn_validate_version_tag_or_exit "$version"
  for file in "$name.wasm" "$name.wasm.sha256"; do
    if [ -n "${MN_CLIENT_DIST_DIR:-}" ]; then
      cp "$MN_CLIENT_DIST_DIR/$file" "$dest/$file" || return 1
    else
      url="https://artifactregistry.googleapis.com/download/v1/projects/$project/locations/$region/repositories/$repo/files/$package%3A$version%3A$file:download?alt=media"
      curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$url" -o "$dest/$file" || {
        print_error "Cannot download $package $version ($file) from GAR."
        return 1
      }
    fi
  done
  expected=$(awk 'NR == 1 {print $1}' "$dest/$name.wasm.sha256")
  if command -v shasum >/dev/null; then actual=$(shasum -a 256 "$dest/$name.wasm"); else actual=$(sha256sum "$dest/$name.wasm"); fi
  if ! [[ "$expected" =~ ^[a-fA-F0-9]{64}$ ]] || [ "${actual%% *}" != "$expected" ]; then
    print_error "Invalid checksum for $name.wasm."
    return 1
  fi
  if [ "$(od -An -tx1 -N8 "$dest/$name.wasm" | tr -d ' \n')" != 0061736d0d000100 ]; then
    print_error "$name.wasm is not a WebAssembly component."
    return 1
  fi
}

function mn_stage_client_commands() {
  local stage=$1 command repo ref target tag component_tag cli_tag api_tag
  shift
  tag="${MN_CLIENT_VERSION:-$MN_DEFAULT_CLIENT_VERSION}"
  if [ "$MN_INSTALL_ROLE" = client ]; then tag="${MN_CLIENT_VERSION:-${MN_INSTALL_VERSION:-$tag}}"; fi
  component_tag="${MN_CLIENT_VERSION:-}"
  if [ "$MN_INSTALL_ROLE" = client ]; then component_tag="${component_tag:-${MN_INSTALL_VERSION:-}}"; fi
  cli_tag="${MN_CLI_VERSION_OVERRIDE:-${MN_CLI_VERSION:-${component_tag:-$MN_DEFAULT_CLI_VERSION}}}"
  api_tag="${MN_API_VERSION_OVERRIDE:-${MN_API_VERSION:-${component_tag:-$MN_DEFAULT_API_VERSION}}}"
  tag="v${tag#v}"
  cli_tag="v${cli_tag#v}"
  api_tag="v${api_tag#v}"
  for command in "$@"; do
    case "$command" in mn)
      repo=mn-cli
      ref="$cli_tag"
      ;;
    mn-web-ui-server)
      repo=mn-api
      ref="${MN_WEB_UI_SERVER_VERSION:-${MN_API_VERSION_OVERRIDE:-$MN_DEFAULT_WEB_UI_SERVER_VERSION}}"
      ref="v${ref#v}"
      ;;
    mn-api)
      repo=mn-api
      ref="$api_tag"
      ;;
    *)
      repo=mn-client-support
      ref="$tag"
      ;;
    esac
    if [ "$command" = mn-web-ui-server ]; then
      target="$(mn_client_target)" || return 1
      mn_client_asset "$command" "$ref" "$stage/bin/$command" "$target" || return 1
    else
      mn_client_wasm_asset "$command" "$repo" "$ref" "$stage/bin" || return 1
    fi
  done
}

function mn_install_wasm_clients() (
  set -e
  local stage gen command
  local -a commands=(mn-client-support)
  if [ "${INSTALL_CLI:-Y}" = Y ]; then
    commands+=(mn)
  fi
  if [ "${INSTALL_API:-Y}" = Y ]; then commands+=(mn-api); fi
  if [ "${INSTALL_WEB_UI:-N}" = Y ]; then commands+=(mn-web-ui-server); fi
  mkdir -p "$INSTALL_DIR/bin" "$INSTALL_DIR/client-releases"
  stage="$(mktemp -d "$INSTALL_DIR/client-releases/.stage.XXXXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  mkdir "$stage/bin"
  mn_client_engine "$stage" || return 1
  mn_stage_client_commands "$stage" "${commands[@]}" || return 1
  "$stage/bin/wasmtime" run -C cache=n "$stage/bin/mn-client-support.wasm" --print-launcher >"$stage/launcher" || return 1
  if [ "${MN_INSTALL_MODE:-}" = binary ] && grep -Eq '(^|[[:space:]])git[[:space:]]+clone([[:space:]]|$)' "$stage/launcher"; then
    print_error "The selected Wasm client-support release is incompatible: blueprint catalog Git operations must run inside the runtime container. Select a newer client-support release with runtime catalog support."
    return 1
  fi
  chmod 755 "$stage/launcher"
  for command in "${commands[@]}"; do
    if [ "$command" != mn-web-ui-server ]; then
      cp "$stage/launcher" "$stage/bin/$command" || return 1
    fi
    if ! "$stage/bin/$command" --version >/dev/null; then
      print_error "Could not run the staged $command executable. Check the client build or release target and rerun."
      return 1
    fi
  done
  # Keep running API processes paired with their original support executable.
  # The shared link changes only after every binary is present and executable.
  gen="$(mktemp -d "$INSTALL_DIR/client-releases/wasm.XXXXXXXX")"
  mv "$stage/bin" "$gen/bin"
  ln -s "client-releases/${gen##*/}" "$stage/active"
  # GNU and BSD mv expose different flags for replacing a directory symlink.
  mv -fT "$stage/active" "$INSTALL_DIR/client-current" 2>/dev/null ||
    mv -fh "$stage/active" "$INSTALL_DIR/client-current"
  for command in "${commands[@]}"; do
    ln -s "../client-current/bin/$command" "$stage/$command"
    mv -f "$stage/$command" "$BIN_DIR/"
  done
  print_detail "Command links: $INSTALL_DIR/bin"
)

function mn_install_client_stage() {
  [ -n "$MN_INSTALL_CLIENT_COMPONENTS" ] || return 0
  mn_print_stage "Installing the client"
  print_step "Installing Wasm client commands in $BIN_DIR"
  mn_install_wasm_clients
  if [ "$MN_INSTALL_ROLE" = client ]; then
    "$BIN_DIR/mn-client-support" init-client
  fi
  mn_write_shell_environment
  mn_print_stage_result "Client installation" "$MN_INSTALL_CLIENT_COMPONENTS ready"
}

function mn_install_web_package() {
  [ "${INSTALL_WEB_UI:-N}" = Y ] || return 0
  local source destination="$INSTALL_DIR/webui"
  for source in "$@"; do
    if [ -z "$source" ] || { [ ! -f "$source/dist/index.html" ] && [ ! -f "$source/index.html" ]; }; then
      continue
    fi
    [ "${MN_WEB_UI_STAGE_ONLY:-N}" != Y ] || return 0
    source="$(cd "$source" && pwd -P)"
    if [ -L "$destination" ] || [ ! -e "$destination" ]; then
      ln -sfn "$source" "$destination"
      return
    fi
    if [ -f "$destination/dist/index.html" ] || [ -f "$destination/index.html" ]; then return; fi
    if [ ! -e "$INSTALL_DIR/web-ui-source" ] || [ -L "$INSTALL_DIR/web-ui-source" ]; then
      ln -sfn "$source" "$INSTALL_DIR/web-ui-source"
      return
    fi
  done
  local registry="${MN_WEB_UI_NPM_REGISTRY:-https://${MN_GAR_LOCATION:-$MN_DEFAULT_PYTHON_GAR_LOCATION}-npm.pkg.dev/${MN_GAR_PROJECT:-$MN_DEFAULT_CORE_GAR_PROJECT}/${MN_GAR_NPM_REPOSITORY:-$MN_DEFAULT_WEB_UI_GAR_NPM_REPOSITORY}/}"
  local version="${MN_WEB_UI_PACKAGE_VERSION:-${MN_DEFAULT_WEB_UI_VERSION#v}}"
  print_step "Installing the Web UI assets for the native server"
  "${MN_WEB_UI_PYTHON:-${VENV_DIR}/bin/python}" - "$INSTALL_DIR" "$registry" "$version" "${MN_WEB_UI_STAGE_ONLY:-N}" <<'PY_WEB_DIST'
import base64, hashlib, json, os, shutil, sys, tarfile, tempfile, urllib.request
from pathlib import Path, PurePosixPath
from urllib.parse import quote, urlsplit

home, registry, version = Path(sys.argv[1]), sys.argv[2].rstrip("/"), sys.argv[3]
target = home / "web-ui-assets" / version
if not (target / "dist/index.html").is_file():
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        tmp = Path(tmp)
        if urlsplit(registry).scheme != "https":
            raise SystemExit("The Web UI package registry must use HTTPS.")
        with urllib.request.urlopen(f"{registry}/mirrorneuron-web-ui/{quote(version, safe='')}", timeout=30) as response:
            artifact = json.load(response)["dist"]
        if urlsplit(artifact["tarball"]).scheme != "https":
            raise SystemExit("The Web UI download must use HTTPS.")
        with urllib.request.urlopen(artifact["tarball"], timeout=60) as response, (tmp / "package.tgz").open("wb") as out:
            shutil.copyfileobj(response, out)
        with (tmp / "package.tgz").open("rb") as source:
            digest = base64.b64encode(hashlib.file_digest(source, "sha512").digest()).decode()
        if "sha512-" + digest not in artifact["integrity"].split():
            raise SystemExit("Invalid Web UI package checksum.")
        with tarfile.open(tmp / "package.tgz") as archive:
            for item in archive:
                name = PurePosixPath(item.name)
                if name.parts[:2] != ("package", "dist") or not item.isfile():
                    continue
                if ".." in name.parts:
                    raise SystemExit("Invalid Web UI asset path.")
                out = tmp.joinpath("site", *name.parts[1:])
                out.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(item) as source, out.open("xb") as destination:
                    shutil.copyfileobj(source, destination)
        if not (tmp / "site/dist/index.html").is_file():
            raise SystemExit("Web UI package is missing dist/index.html.")
        os.rename(tmp / "site", target)
if sys.argv[4] == "Y":
    raise SystemExit(0)
for name in ("webui", "web-ui-source"):
    link = home / name
    if link.is_symlink() or not link.exists():
        with tempfile.TemporaryDirectory(dir=home) as tmp:
            stage = Path(tmp) / "active"
            stage.symlink_to(target)
            os.replace(stage, link)
        break
else:
    raise SystemExit("Existing Web UI directories occupy both managed asset locations.")
PY_WEB_DIST
}

function mn_install_client() {
  local arg confirmation="" reinstall=Y
  while [ "$#" -gt 0 ]; do
    arg="$1"
    shift
    case "$arg" in
    --no-reinstall) reinstall=N ;;
    --no-start | --no-web-ui | --no-redis | --no-agents | --no-context-engine | --no-openshell | --cli | --api) ;;
    --gar-project | --gar-location | --gar-repository)
      [ "$#" -gt 0 ] || {
        print_error "Missing value after $arg."
        return 1
      }
      case "$arg" in
      --gar-project) MN_GAR_PROJECT=$1 ;;
      --gar-location) MN_GAR_LOCATION=$1 ;;
      --gar-repository) MN_CLIENT_GAR_REPOSITORY=$1 ;;
      esac
      shift
      ;;
    --cli-version | --api-version)
      [ "$#" -gt 0 ] || {
        print_error "Missing version after $arg."
        return 1
      }
      mn_validate_version_tag_or_exit "$1"
      if [ "$arg" = --cli-version ]; then MN_CLI_VERSION="$1"; else MN_API_VERSION="$1"; fi
      shift
      ;;
    *)
      print_error "$arg conflicts with --no-runtime. Client mode installs the Rust CLI, API and client support."
      return 1
      ;;
    esac
  done
  mn_reset_resolve_home_or_exit
  INSTALL_DIR="$MN_RESET_HOME"
  export MN_HOME="$INSTALL_DIR"
  BIN_DIR="$INSTALL_DIR/bin"
  INSTALL_CLI=Y
  INSTALL_API=Y
  INSTALL_WEB_UI=N
  print_header
  mn_print_install_summary
  mn_report_system
  if [ -L "$BIN_DIR" ] || [ -L "$INSTALL_DIR/client-releases" ] || [ -e "$INSTALL_DIR/docker-compose.yml" ] || [ -e "$INSTALL_DIR/docker-compose.env" ] ||
    { [ -d "$INSTALL_DIR" ] && [ -n "$(find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ] && ! mn_is_client_home "$INSTALL_DIR"; }; then
    print_error "Choose an empty directory or an existing client installation for MN_HOME."
    return 1
  fi
  if [ "$MN_INSTALL_RESET" = Y ]; then
    printf 'Reset removes this client connection, credentials, logs and downloads. Type YES to continue: ' >&3
    IFS= read -r confirmation || confirmation=""
    if [ "$confirmation" != YES ]; then
      print_warning "Reset cancelled."
      return 0
    fi
  elif [ "$reinstall" = N ] && [ -f "$INSTALL_DIR/client-current/bin/mn.wasm" ] && [ -f "$INSTALL_DIR/client-current/bin/mn-api.wasm" ] && [ -f "$INSTALL_DIR/client-current/bin/mn-client-support.wasm" ] && [ -x "$BIN_DIR/mn" ] && [ -x "$BIN_DIR/mn-api" ] && [ -x "$BIN_DIR/mn-client-support" ]; then
    print_success "Keeping the existing Wasm client."
    return 0
  fi
  if [ "$MN_INSTALL_RESET" = Y ]; then
    mn_preflight_reset || return 1
    rm -f "$INSTALL_DIR/client.json" "$INSTALL_DIR/api.token"
    rm -rf "$INSTALL_DIR/outputs" "$INSTALL_DIR/logs"
  fi
  umask 077
  mkdir -p "$INSTALL_DIR"
  if [ ! -f "$INSTALL_DIR/install_metadata.json" ]; then
    printf '{"install_role":"client","install_type":"%s"}\n' "$MN_INSTALL_MODE" >"$INSTALL_DIR/install_metadata.json"
  fi
  mn_persist_blueprint_catalog "$INSTALL_DIR/blueprint-catalog.env"
  mn_install_client_stage
  mn_print_install_complete
}

run_install_binary() {
  # Never let pip block the installer by asking for input.
  export PIP_NO_INPUT="${PIP_NO_INPUT:-1}"

  SCRIPT_DIR="$(mn_script_dir)"
  INSTALL_DIR="${MN_HOME:-${HOME}/.mn}"
  if [ -d "$INSTALL_DIR" ]; then
    INSTALL_DIR="$(cd "$INSTALL_DIR" && pwd -P)"
  elif [ -d "$(dirname "$INSTALL_DIR")" ]; then
    INSTALL_DIR="$(cd "$(dirname "$INSTALL_DIR")" && pwd -P)/$(basename "$INSTALL_DIR")"
  fi
  BIN_DIR="${INSTALL_DIR}/bin"
  VENV_DIR="${INSTALL_DIR}/venv"
  MN_WEB_UI_PACKAGE_VERSION="${MN_WEB_UI_PACKAGE_VERSION:-}"
  RUNTIME_COMPOSE_TEMPLATE="${MN_RUNTIME_COMPOSE_TEMPLATE:-}"
  RUNTIME_COMPOSE_FILE="${INSTALL_DIR}/docker-compose.yml"
  RUNTIME_COMPOSE_ENV="${INSTALL_DIR}/docker-compose.env"
  INSTALL_VERSION="${MN_INSTALL_VERSION:-}"
  CORE_RELEASE_TAG=""
  CORE_INSTALL_VERSION="${MN_CORE_VERSION:-}"
  SDK_INSTALL_VERSION="${MN_SDK_VERSION:-}"
  CLI_INSTALL_VERSION="${MN_CLI_VERSION:-}"
  API_INSTALL_VERSION="${MN_API_VERSION:-}"
  WEB_UI_INSTALL_VERSION="${MN_WEB_UI_VERSION:-}"
  DEFAULT_CLI_INSTALL_VERSION="$MN_DEFAULT_CLI_VERSION"
  DEFAULT_API_INSTALL_VERSION="$MN_DEFAULT_API_VERSION"
  DEFAULT_WEB_UI_INSTALL_VERSION="$MN_DEFAULT_WEB_UI_VERSION"
  CORE_IMAGE="${MN_CORE_IMAGE:-}"
  CORE_GAR_PROJECT="${MN_CORE_GAR_PROJECT:-$MN_DEFAULT_CORE_GAR_PROJECT}"
  CORE_GAR_LOCATION="${MN_CORE_GAR_LOCATION:-$MN_DEFAULT_CORE_GAR_LOCATION}"
  CORE_GAR_REPOSITORY="${MN_CORE_GAR_DOCKER_REPOSITORY:-$MN_DEFAULT_CORE_GAR_DOCKER_REPOSITORY}"
  CORE_GAR_IMAGE_NAME="${MN_CORE_GAR_DOCKER_IMAGE_NAME:-$MN_DEFAULT_CORE_GAR_DOCKER_IMAGE_NAME}"
  MN_PACKAGE_VERSION=""
  MN_MOTIFS_ROOT="${MN_MOTIFS_ROOT:-}"
  PACKAGE_INDEX_FILE="${MN_PACKAGE_INDEX_FILE:-}"
  PACKAGE_INDEX_VERSION="${MN_PACKAGE_INDEX_VERSION:-}"
  MN_GAR_PROJECT="${MN_GAR_PROJECT:-}"
  MN_GAR_LOCATION="${MN_GAR_LOCATION:-$MN_DEFAULT_PYTHON_GAR_LOCATION}"
  MN_GAR_REPOSITORY="${MN_GAR_REPOSITORY:-$MN_DEFAULT_PYTHON_GAR_REPOSITORY}"
  # The container preparation subshell does not change this parent value.
  # shellcheck disable=SC2031
  MN_PIP_INDEX_URL="${MN_PIP_INDEX_URL:-${MN_PYTHON_INDEX_URL:-}}"
  MN_PIP_EXTRA_INDEX_URL="${MN_PIP_EXTRA_INDEX_URL:-${MN_PYTHON_EXTRA_INDEX_URL:-https://pypi.org/simple}}"
  MN_HOST_HOME_DIR="${MN_HOST_HOME_DIR:-${MN_HOST_MN_DIR:-${INSTALL_DIR}}}"
  MN_HOST_ARTIFACTS_DIR="${MN_HOST_ARTIFACTS_DIR:-${MN_HOST_HOME_DIR}/runs}"
  MN_HOST_BLOB_STORE_DIR="${MN_HOST_BLOB_STORE_DIR:-${MN_HOST_HOME_DIR}/blobs}"
  MN_HOST_SHARED_STORAGE_ROOT="${MN_HOST_SHARED_STORAGE_ROOT:-${MN_HOST_SHARED_ARTIFACT_ROOT:-${MN_HOST_HOME_DIR}/shared}}"
  MN_SYNCTHING_ENABLED="${MN_SYNCTHING_ENABLED:-auto}"
  MN_SYNCTHING_IMAGE="${MN_SYNCTHING_IMAGE:-$MN_DEFAULT_SYNCTHING_IMAGE}"
  MN_SYNCTHING_RESCAN_INTERVAL_SECONDS="${MN_SYNCTHING_RESCAN_INTERVAL_SECONDS:-3600}"
  MN_BLUEPRINT_PYTHON_ENVS_DIR="${MN_BLUEPRINT_PYTHON_ENVS_DIR:-}"
  INSTALL_METADATA_FILE="${INSTALL_DIR}/install_metadata.json"
  INSTALL_WEB_UI="Y"
  INSTALL_REDIS="Y"
  INSTALL_CONTEXT_ENGINE="Y"
  MN_OPENSHELL_MODE="${MN_OPENSHELL_MODE:-lazy}"
  INSTALL_CLI="Y"
  INSTALL_API="Y"
  START_NOW="Y"
  REINSTALL="Y"

  function usage() {
    local script_name="${MN_INSTALL_SCRIPT_NAME:-$(basename "$0")}"
    cat >&3 <<EOF
Usage: ./$script_name [options]

Installs MirrorNeuron from released artifacts and packages. Choose components with the options below.

Options:
  --version TAG                 Installer label (client-only: artifact version). Default: ${MN_DEFAULT_INSTALL_VERSION}.
  --yes                         Use component defaults and require non-interactive sudo.
  --interactive                 Ask each install question before proceeding.
  --reset                       Permanently clear runtime data first; requires typing YES.
  -v, --verbose                 Show installation details and command paths.
  --no-reinstall                Keep an existing install instead of overwriting it.
  --web-ui / --no-web-ui        Enable or skip the native Web UI.
  --redis / --no-redis          Enable or skip Redis Podman setup.
  --context-engine / --no-context-engine
                                Enable or skip Membrane context engine setup.
  --openshell / --no-openshell  Allow or disable Docker workers, which OpenShell isolates.
  --syncthing / --no-syncthing  Enable or skip Syncthing shared-storage replication.
  --start / --no-start          Start or skip starting MirrorNeuron after install.

Client component options:
  --python-components LIST      Install only these client components: cli,api.
                                Use all or none as shortcuts.
  --cli / --no-cli
  --api / --no-api

Release options:
  --version TAG                 Full installs retain this script's independent component pins.
  --core-version TAG            Pin MirrorNeuron core. Env: MN_CORE_VERSION.
  --sdk-version TAG             Pin mn-sdk. Env: MN_SDK_VERSION. Default: ${MN_DEFAULT_SDK_VERSION}.
  --cli-version TAG             Pin the mn Wasm CLI. Env: MN_CLI_VERSION.
  --api-version TAG             Pin the mn-api Wasm component. Env: MN_API_VERSION.
  --web-ui-version TAG          Pin mirrorneuron-web-ui. Env: MN_WEB_UI_VERSION.
  --gar-project PROJECT         Same as MN_GAR_PROJECT. Overrides the default public package index.
  --gar-location LOCATION       Same as MN_GAR_LOCATION. Default: us-central1.
  --gar-repository NAME         Same as MN_GAR_REPOSITORY. Default: agent-skills.
  --python-index-url URL        Same as MN_PIP_INDEX_URL. Default: ${MN_DEFAULT_PIP_INDEX_URL}
  --python-extra-index-url URL  Additional dependency index. Default: https://pypi.org/simple.
  MN_HOME=/path                 Override the runtime state directory. Defaults to ${HOME}/.mn.
  -h, --help                    Show this help.

Examples:
  ./$script_name --no-web-ui
  ./$script_name --version ${MN_DEFAULT_INSTALL_VERSION}
  ./$script_name --interactive
  ./$script_name --no-web-ui --python-components api
  ./$script_name --gar-project my-gcp-project --gar-repository agent-skills
  ./$script_name --python-index-url https://us-central1-python.pkg.dev/my-gcp-project/agent-skills/simple/
  ./$script_name --version ${MN_DEFAULT_INSTALL_VERSION} --no-web-ui
  ./$script_name --core-version ${MN_DEFAULT_INSTALL_VERSION} --sdk-version ${MN_DEFAULT_SDK_VERSION} --cli-version ${MN_DEFAULT_INSTALL_VERSION} --api-version ${MN_DEFAULT_INSTALL_VERSION} --web-ui-version ${MN_DEFAULT_INSTALL_VERSION}
EOF
  }

  function set_python_components() {
    local value="$1"
    local component
    local -a components

    INSTALL_CLI="N"
    INSTALL_API="N"

    IFS=',' read -r -a components <<<"$value"
    for component in ${components[@]+"${components[@]}"}; do
      component="$(echo "$component" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
      case "$component" in
      all)
        INSTALL_CLI="Y"
        INSTALL_API="Y"
        ;;
      none) ;;
      cli)
        INSTALL_CLI="Y"
        ;;
      api)
        INSTALL_API="Y"
        ;;
      "") ;;
      *)
        print_error "Unknown client component: $component"
        usage
        exit 1
        ;;
      esac
    done
  }

  while [ "$#" -gt 0 ]; do
    case "$1" in
    --no-reinstall) REINSTALL="N" ;;
    --web-ui) INSTALL_WEB_UI="Y" ;;
    --no-web-ui) INSTALL_WEB_UI="N" ;;
    --redis) INSTALL_REDIS="Y" ;;
    --no-redis) INSTALL_REDIS="N" ;;
    --context-engine) INSTALL_CONTEXT_ENGINE="Y" ;;
    --no-context-engine) INSTALL_CONTEXT_ENGINE="N" ;;
    --openshell) MN_OPENSHELL_MODE=lazy ;;
    --no-openshell) MN_OPENSHELL_MODE=disabled ;;
    --syncthing) MN_SYNCTHING_ENABLED="auto" ;;
    --no-syncthing) MN_SYNCTHING_ENABLED="0" ;;
    --start) START_NOW="Y" ;;
    --no-start) START_NOW="N" ;;
    --cli) INSTALL_CLI="Y" ;;
    --no-cli) INSTALL_CLI="N" ;;
    --api) INSTALL_API="Y" ;;
    --no-api) INSTALL_API="N" ;;
    --version)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--version requires a release tag such as ${MN_DEFAULT_INSTALL_VERSION}."
        usage
        exit 1
      fi
      INSTALL_VERSION="$1"
      ;;
    --version=*)
      INSTALL_VERSION="${1#*=}"
      ;;
    --core-version)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--core-version requires a release tag such as ${MN_DEFAULT_INSTALL_VERSION}."
        usage
        exit 1
      fi
      CORE_INSTALL_VERSION="$1"
      ;;
    --core-version=*)
      CORE_INSTALL_VERSION="${1#*=}"
      ;;
    --sdk-version)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--sdk-version requires a release tag such as ${MN_DEFAULT_SDK_VERSION}."
        usage
        exit 1
      fi
      SDK_INSTALL_VERSION="$1"
      ;;
    --sdk-version=*)
      SDK_INSTALL_VERSION="${1#*=}"
      ;;
    --cli-version)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--cli-version requires a release tag such as ${MN_DEFAULT_INSTALL_VERSION}."
        usage
        exit 1
      fi
      CLI_INSTALL_VERSION="$1"
      ;;
    --cli-version=*)
      CLI_INSTALL_VERSION="${1#*=}"
      ;;
    --api-version)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--api-version requires a release tag such as ${MN_DEFAULT_INSTALL_VERSION}."
        usage
        exit 1
      fi
      API_INSTALL_VERSION="$1"
      ;;
    --api-version=*)
      API_INSTALL_VERSION="${1#*=}"
      ;;
    --web-ui-version)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--web-ui-version requires a release tag such as ${MN_DEFAULT_INSTALL_VERSION}."
        usage
        exit 1
      fi
      WEB_UI_INSTALL_VERSION="$1"
      ;;
    --web-ui-version=*)
      WEB_UI_INSTALL_VERSION="${1#*=}"
      ;;
    --python-components)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--python-components requires a value."
        usage
        exit 1
      fi
      set_python_components "$1"
      ;;
    --python-components=*)
      set_python_components "${1#*=}"
      ;;
    --gar-project)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--gar-project requires a value."
        usage
        exit 1
      fi
      MN_GAR_PROJECT="$1"
      ;;
    --gar-project=*)
      MN_GAR_PROJECT="${1#*=}"
      ;;
    --gar-location)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--gar-location requires a value."
        usage
        exit 1
      fi
      MN_GAR_LOCATION="$1"
      ;;
    --gar-location=*)
      MN_GAR_LOCATION="${1#*=}"
      ;;
    --gar-repository)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--gar-repository requires a value."
        usage
        exit 1
      fi
      MN_GAR_REPOSITORY="$1"
      ;;
    --gar-repository=*)
      MN_GAR_REPOSITORY="${1#*=}"
      ;;
    --python-index-url)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--python-index-url requires a value."
        usage
        exit 1
      fi
      MN_PIP_INDEX_URL="$1"
      ;;
    --python-index-url=*)
      MN_PIP_INDEX_URL="${1#*=}"
      ;;
    --python-extra-index-url)
      shift
      if [ "$#" -eq 0 ]; then
        print_error "--python-extra-index-url requires a value."
        usage
        exit 1
      fi
      MN_PIP_EXTRA_INDEX_URL="$1"
      ;;
    --python-extra-index-url=*)
      MN_PIP_EXTRA_INDEX_URL="${1#*=}"
      ;;
    --python | --python=*)
      print_error "--python selects a source-build interpreter. Use install_dev.sh."
      exit 1
      ;;
    --no-managed-python) ;; # Retained for automation using older release installers.
    -h | --help)
      usage
      exit 0
      ;;
    *)
      print_error "Unknown option: $1"
      printf 'Use ./install.sh --help for common options or --help-all for the full reference.\n' >&3
      exit 1
      ;;
    esac
    shift
  done

  function finalize_binary_install_version() {
    # Only explicit component overrides may replace a snapshot's package pins.
    MN_CLI_VERSION_OVERRIDE="${CLI_INSTALL_VERSION#v}"
    MN_API_VERSION_OVERRIDE="${API_INSTALL_VERSION#v}"
    if [ -z "$INSTALL_VERSION" ] && [ -n "$CORE_INSTALL_VERSION" ]; then
      INSTALL_VERSION="$CORE_INSTALL_VERSION"
    fi
    INSTALL_VERSION="${INSTALL_VERSION:-$MN_DEFAULT_INSTALL_VERSION}"
    mn_validate_version_tag_or_exit "$INSTALL_VERSION"

    # Each component uses its explicit pin from the current release contract.
    CORE_INSTALL_VERSION="${CORE_INSTALL_VERSION:-$MN_DEFAULT_CORE_VERSION}"
    SDK_INSTALL_VERSION="v$(printf '%s' "${SDK_INSTALL_VERSION:-$MN_DEFAULT_SDK_VERSION}" | sed 's/^v//')"
    MOTIFS_INSTALL_VERSION="v$(printf '%s' "${MN_MOTIFS_VERSION:-$MN_DEFAULT_MOTIFS_VERSION}" | sed 's/^v//')"
    SKILLS_WASM_INSTALL_VERSION="v$(printf '%s' "${MN_SKILLS_WASM_VERSION:-$MN_DEFAULT_SKILLS_WASM_VERSION}" | sed 's/^v//')"
    CLI_INSTALL_VERSION="${CLI_INSTALL_VERSION:-$DEFAULT_CLI_INSTALL_VERSION}"
    API_INSTALL_VERSION="${API_INSTALL_VERSION:-$DEFAULT_API_INSTALL_VERSION}"
    WEB_UI_INSTALL_VERSION="${WEB_UI_INSTALL_VERSION:-$DEFAULT_WEB_UI_INSTALL_VERSION}"
    PACKAGE_INDEX_VERSION="${PACKAGE_INDEX_VERSION:-$MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION}"
    MN_INSTALL_SUPPORT_VERSION="${MN_INSTALL_SUPPORT_VERSION:-$MN_DEFAULT_INSTALL_SUPPORT_VERSION}"
    mn_validate_version_tag_or_exit "$CORE_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$SDK_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$MOTIFS_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$SKILLS_WASM_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$CLI_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$API_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$WEB_UI_INSTALL_VERSION"
    mn_validate_version_tag_or_exit "$PACKAGE_INDEX_VERSION"
    mn_validate_version_tag_or_exit "$MN_INSTALL_SUPPORT_VERSION"
    MN_INSTALL_VERSION="$INSTALL_VERSION"
    CORE_RELEASE_TAG="$CORE_INSTALL_VERSION"
    MN_WEB_UI_PACKAGE_VERSION="${MN_WEB_UI_PACKAGE_VERSION:-$(mn_web_ui_package_version_from_tag "$WEB_UI_INSTALL_VERSION")}"
    RUNTIME_COMPOSE_TEMPLATE="${RUNTIME_COMPOSE_TEMPLATE:-${SCRIPT_DIR}/install_support/${MN_INSTALL_SUPPORT_VERSION}/docker-compose.yml}"
    PACKAGE_INDEX_FILE="${PACKAGE_INDEX_FILE:-${SCRIPT_DIR}/install_support/${PACKAGE_INDEX_VERSION}/package-index/python-packages.toml}"
    export MN_INSTALL_VERSION
  }

  finalize_binary_install_version

  function require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
      print_error "'$1' is required but not installed."
      exit 1
    fi
  }

  function curl_github() {
    local token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
    if [ -n "$token" ]; then
      curl -H "Authorization: Bearer $token" "$@"
    else
      curl "$@"
    fi
  }

  function validate_selections() {

    if [ "$INSTALL_WEB_UI" = "Y" ] && [ "$INSTALL_API" != "Y" ]; then
      print_warning "Installing Web UI without the API package. The UI will need an API service from another install."
    fi
  }

  function core_gar_image_for_tag() {
    local tag="$1"

    if [ -n "$CORE_IMAGE" ]; then
      printf '%s' "$CORE_IMAGE"
      return
    fi

    printf '%s-docker.pkg.dev/%s/%s/%s:%s' \
      "$CORE_GAR_LOCATION" \
      "$CORE_GAR_PROJECT" \
      "$CORE_GAR_REPOSITORY" \
      "$CORE_GAR_IMAGE_NAME" \
      "$tag"
  }

  function install_core_from_gar() {
    local tag image image_version image_revision image_digest

    tag="$CORE_RELEASE_TAG"
    image="$(core_gar_image_for_tag "$tag")"
    print_detail "Pulling Core GAR image $image."

    if ! mn_pull_public_gar_image "$image"; then
      print_error "Could not pull the required Core GAR image: $image"
      print_error "Binary installs require this immutable Core image. Verify the release image is published and public, then retry."
      exit 1
    fi

    image_version="$(podman image inspect --format '{{ index .Config.Labels "org.opencontainers.image.version" }}' "$image" 2>/dev/null || true)"
    image_revision="$(podman image inspect --format '{{ index .Config.Labels "org.opencontainers.image.revision" }}' "$image" 2>/dev/null || true)"
    image_digest="$(podman image inspect --format '{{ index .RepoDigests 0 }}' "$image" 2>/dev/null || true)"
    image_digest="${image_digest##*@}"

    if [ "$image_version" != "$tag" ]; then
      print_error "Core GAR image version label mismatch: expected $tag, got ${image_version:-missing}."
      exit 1
    fi
    if [[ ! "$image_digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
      print_error "Core GAR image did not expose a valid manifest digest: ${image_digest:-missing}."
      exit 1
    fi

    if [ "${MN_CORE_STAGE_ONLY:-N}" != Y ]; then podman image tag "$image" mirror-neuron-core:latest; fi
    mkdir -p "$INSTALL_DIR"
    mn_container_command "$INSTALL_DIR" "$image" python3 - "$INSTALL_METADATA_FILE" "$tag" "$image" "$image_digest" "$image_revision" "$MN_INSTALL_ROLE" <<'PY_METADATA'
import json, os, sys, tempfile
from pathlib import Path
from datetime import datetime, timezone
path = Path(sys.argv[1])
metadata = json.loads(path.read_text()) if path.exists() else {}
metadata.update(dict(zip(("core_release_tag", "core_image", "core_image_digest", "core_image_revision"), sys.argv[2:6])))
metadata["updated_at"] = datetime.now(timezone.utc).isoformat()
metadata["install_role"] = sys.argv[6]
fd, name = tempfile.mkstemp(dir=path.parent, prefix=".install-metadata-")
with os.fdopen(fd, "w") as stream:
    json.dump(metadata, stream, indent=2)
    stream.write("\n")
os.replace(name, path)
PY_METADATA
  }

  function install_core_from_release() {
    install_core_from_gar
  }

  function compose_profiles() {
    local profiles=()
    [ "$INSTALL_CONTEXT_ENGINE" = "Y" ] && profiles+=("context")
    case "$(printf '%s' "$MN_SYNCTHING_ENABLED" | tr '[:upper:]' '[:lower:]')" in
    '' | 0 | false | no | n | off | disabled) ;;
    *) profiles+=("syncthing") ;;
    esac
    if [ "${#profiles[@]}" -eq 0 ]; then
      printf ''
      return 0
    fi
    local IFS=,
    printf '%s' "${profiles[*]}"
  }

  function generate_mn_secret() {
    local secret

    if command -v openssl >/dev/null 2>&1; then
      if secret="$(openssl rand -hex 32 2>/dev/null)" && [ -n "$secret" ]; then
        printf '%s\n' "$secret"
        return 0
      fi
    fi

    if command -v od >/dev/null 2>&1 && [ -r /dev/urandom ]; then
      if secret="$(od -An -N32 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" && [ -n "$secret" ]; then
        printf '%s\n' "$secret"
        return 0
      fi
    fi

    return 1
  }

  function resolve_secret_file() {
    local env_value="$1"
    local file="$2"
    local label="$3"
    local value

    case "$label:$env_value" in
    MN_GRPC_AUTH_TOKEN:mirror_neuron_password | MN_GRPC_ADMIN_TOKEN:mirror_neuron_password_admin) env_value="" ;;
    esac
    if [ -n "$env_value" ] && [ "$env_value" != "mirrorneuron" ]; then
      printf '%s\n' "$env_value" >"$file"
      chmod 600 "$file" 2>/dev/null || true
      printf '%s\n' "$env_value"
      return 0
    fi

    mkdir -p "$INSTALL_DIR"
    if [ -s "$file" ]; then
      value="$(tr -d '[:space:]' <"$file")"
      case "$label:$value" in
      MN_GRPC_AUTH_TOKEN:mirror_neuron_password | MN_GRPC_ADMIN_TOKEN:mirror_neuron_password_admin) value="" ;;
      esac
      if [ -n "$value" ] && [ "$value" != "mirrorneuron" ]; then
        chmod 600 "$file" 2>/dev/null || true
        printf '%s\n' "$value"
        return 0
      fi
    fi

    if ! value="$(generate_mn_secret)"; then
      value=""
    fi
    if [ -z "$value" ]; then
      print_error "Failed to generate ${label}."
      exit 1
    fi
    printf '%s\n' "$value" >"$file"
    chmod 600 "$file" 2>/dev/null || true
    printf '%s\n' "$value"
  }

  function resolve_mn_cookie() {
    resolve_secret_file "${MN_COOKIE:-}" "${INSTALL_DIR}/erlang.cookie" "MN_COOKIE"
  }

  function resolve_network_token() {
    resolve_secret_file "${MN_NETWORK_JOIN_TOKEN:-}" "${INSTALL_DIR}/network.token" "MN_NETWORK_JOIN_TOKEN"
  }

  function derive_network_secret() {
    local token="$1"
    local label="$2"
    local material="mirror-neuron:${label}:${token}"
    local digest

    if command -v shasum >/dev/null 2>&1; then
      if digest="$(printf '%s' "$material" | shasum -a 256 2>/dev/null | awk '{print $1}')" && [ -n "$digest" ]; then
        printf '%s\n' "$digest"
        return 0
      fi
    fi

    if command -v sha256sum >/dev/null 2>&1; then
      if digest="$(printf '%s' "$material" | sha256sum 2>/dev/null | awk '{print $1}')" && [ -n "$digest" ]; then
        printf '%s\n' "$digest"
        return 0
      fi
    fi

    if command -v openssl >/dev/null 2>&1; then
      if digest="$(printf '%s' "$material" | openssl dgst -sha256 -r 2>/dev/null | awk '{print $1}')" && [ -n "$digest" ]; then
        printf '%s\n' "$digest"
        return 0
      fi
    fi

    print_error "Need shasum, sha256sum, or a working openssl to derive Redis credentials."
    exit 1
  }

  function resolve_redis_password() {
    local admin_token="$1"
    local password
    password="$(derive_network_secret "$admin_token" "redis")"
    mkdir -p "$INSTALL_DIR"
    printf '%s\n' "$password" >"${INSTALL_DIR}/redis.password"
    chmod 600 "${INSTALL_DIR}/redis.password" 2>/dev/null || true
    printf '%s\n' "$password"
  }
  function ensure_runtime_host_directory() {
    local path="$1"
    local description="$2"
    local override_name="$3"

    if [ -e "$path" ] || [ -L "$path" ]; then
      if [ ! -d "$path" ]; then
        print_error "Expected ${description} to be a directory: ${path}"
        print_error "Move or remove that path, or set ${override_name} to a directory."
        exit 1
      fi
      chmod u+rwx "$path" 2>/dev/null || true
      if [ ! -w "$path" ]; then
        print_error "Expected ${description} to be writable: ${path}"
        print_error "Repair ownership or set ${override_name} to a writable directory."
        exit 1
      fi
      return 0
    fi

    mkdir -p "$path"
    chmod u+rwx "$path" 2>/dev/null || true
  }

  function prepare_litellm_gateway_config() {
    local gateway_dir="${MN_HOST_HOME_DIR}/models/litellm-gateway"
    mkdir -p "$gateway_dir"
    if [ ! -e "${gateway_dir}/config.yaml" ]; then
      printf '{"model_list":[]}\n' >"${gateway_dir}/config.yaml"
    fi
    chmod u+rwX "$gateway_dir" "${gateway_dir}/config.yaml" 2>/dev/null || true
  }

  function write_runtime_compose_files() {
    local context_auth_token profiles network_name network_external network_token redis_password mn_cookie runtime_skills_root runtime_motifs_root runtime_package_index context_memory_enabled otterdesk_context_memory_enabled membrane_engine_tag membrane_engine_image litellm_gateway_bind_host api_host
    local grpc_auth_token grpc_admin_token runtime_port_settings
    grpc_auth_token="$(resolve_secret_file "${MN_GRPC_AUTH_TOKEN:-}" "${INSTALL_DIR}/grpc_auth.token" "MN_GRPC_AUTH_TOKEN")"
    grpc_admin_token="$(resolve_secret_file "${MN_GRPC_ADMIN_TOKEN:-}" "${INSTALL_DIR}/grpc_admin.token" "MN_GRPC_ADMIN_TOKEN")"
    context_auth_token="$(resolve_secret_file "${MN_CONTEXT_AUTH_TOKEN:-}" "${INSTALL_DIR}/context_auth.token" "MN_CONTEXT_AUTH_TOKEN")"
    profiles="$(compose_profiles)"
    api_host="${MN_API_HOST:-localhost}"
    litellm_gateway_bind_host="${MN_LITELLM_GATEWAY_BIND_HOST:-0.0.0.0}"
    network_name="${MN_DOCKER_NETWORK_NAME:-mirror-neuron-runtime}"
    network_external="$(mn_runtime_network_external "$network_name")"
    network_token="$(resolve_network_token)"
    redis_password="$(resolve_redis_password "mirror_neuron_password_admin")"
    mn_cookie="$(resolve_mn_cookie)"
    runtime_skills_root="${MN_SKILLS_ROOT:-${MN_HOST_HOME_DIR}/skills}"
    runtime_motifs_root="${MN_MOTIFS_ROOT:-}"
    runtime_package_index="${MN_PACKAGE_INDEX_FILE:-}"
    membrane_engine_tag="${MN_MEMBRANE_ENGINE_IMAGE_TAG:-$(mn_default_membrane_engine_tag)}"
    if [[ "$membrane_engine_tag" != v* ]]; then
      membrane_engine_tag="v${membrane_engine_tag}"
    fi
    membrane_engine_image="${MN_MEMBRANE_ENGINE_IMAGE:-${MN_CONTEXT_ENGINE_IMAGE:-${MN_DEFAULT_MEMBRANE_GAR_IMAGE}:${membrane_engine_tag}}}"
    context_memory_enabled="${MN_CONTEXT_MEMORY_ENABLED:-1}"
    otterdesk_context_memory_enabled="${OTTERDESK_CONTEXT_MEMORY_ENABLED:-$context_memory_enabled}"
    if [ -n "${PACKAGE_INDEX_FILE:-}" ] && [ -f "$PACKAGE_INDEX_FILE" ]; then
      runtime_package_index="${INSTALL_DIR}/package-index/python-packages.toml"
      mkdir -p "$(dirname "$runtime_package_index")"
      cp "$PACKAGE_INDEX_FILE" "$runtime_package_index"
    fi

    mkdir -p "$INSTALL_DIR"
    mn_prepare_blueprint_host_token "$INSTALL_DIR"
    ensure_runtime_host_directory "$MN_HOST_HOME_DIR" "MirrorNeuron home mount" "MN_HOST_HOME_DIR"
    ensure_runtime_host_directory "$runtime_skills_root" "MirrorNeuron runtime modules root" "MN_SKILLS_ROOT"
    ensure_runtime_host_directory "$MN_HOST_ARTIFACTS_DIR" "run artifacts host mount" "MN_HOST_ARTIFACTS_DIR"
    ensure_runtime_host_directory "$MN_HOST_BLOB_STORE_DIR" "blob store host mount" "MN_HOST_BLOB_STORE_DIR"
    ensure_runtime_host_directory "$MN_HOST_SHARED_STORAGE_ROOT" "shared storage host mount" "MN_HOST_SHARED_STORAGE_ROOT"
    prepare_litellm_gateway_config
    mn_write_runtime_compose_file "$RUNTIME_COMPOSE_TEMPLATE" "$RUNTIME_COMPOSE_FILE"
    mn_restore_federation_settings "$RUNTIME_COMPOSE_ENV"
    runtime_port_settings="$(mn_runtime_port_settings "$RUNTIME_COMPOSE_ENV")"
    cat >"$RUNTIME_COMPOSE_ENV" <<EOF
COMPOSE_PROJECT_NAME=mirror-neuron
COMPOSE_PROFILES=${profiles}
MN_RUNTIME_SDK_IMAGE=${MN_BINARY_IMAGE}
MN_SDK_PYTHON=${BIN_DIR}/mn-runtime-python
MN_HOST_STATE_DIR=${INSTALL_DIR}
MN_HOST_HOME_DIR=${MN_HOST_HOME_DIR}
MN_HOST_ARTIFACTS_DIR=${MN_HOST_ARTIFACTS_DIR}
MN_HOST_BLOB_STORE_DIR=${MN_HOST_BLOB_STORE_DIR}
MN_HOST_SHARED_STORAGE_ROOT=${MN_HOST_SHARED_STORAGE_ROOT}
MN_SYNCTHING_ENABLED=${MN_SYNCTHING_ENABLED}
MN_SYNCTHING_IMAGE=${MN_SYNCTHING_IMAGE}
MN_SYNCTHING_RESCAN_INTERVAL_SECONDS=${MN_SYNCTHING_RESCAN_INTERVAL_SECONDS}
MN_BLUEPRINT_PYTHON_ENVS_DIR=${MN_BLUEPRINT_PYTHON_ENVS_DIR}
MN_MEMBRANE_SOURCE_MODE=image
ENGINE_IMAGE=${membrane_engine_image}
MN_MEMBRANE_ENGINE_IMAGE=${membrane_engine_image}
MN_MEMBRANE_ENGINE_IMAGE_TAG=${membrane_engine_tag}
MN_REDIS_IMAGE=${MN_REDIS_IMAGE:-$MN_DEFAULT_REDIS_IMAGE}
MN_CONTEXT_AUTH_TOKEN=${context_auth_token}
MN_CONTEXT_MODEL_COMPRESSION_ENABLED=true
MN_CONTEXT_OBSERVABILITY=${MN_CONTEXT_OBSERVABILITY:-false}
MN_CONTEXT_TOKEN_COUNTER_FACTORY=${MN_CONTEXT_TOKEN_COUNTER_FACTORY:-}
MN_LLM_MODEL_RUNNER_MODEL=${MN_LLM_MODEL_RUNNER_MODEL:-$MN_DEFAULT_LLM_MODEL_RUNNER_MODEL}
MN_GRPC_BIND_HOST=${MN_GRPC_BIND_HOST:-127.0.0.1}
MN_GRPC_LAN_BIND_HOST=${MN_GRPC_LAN_BIND_HOST:-}
MN_GRPC_LAN_DETECTED_HOST=${MN_GRPC_LAN_DETECTED_HOST:-}
MN_NETWORK_ADVERTISE_HOST=${MN_NETWORK_ADVERTISE_HOST:-}
MN_LITELLM_ADVERTISE_HOST=${MN_LITELLM_ADVERTISE_HOST:-}
MN_SYNCTHING_ADVERTISE_HOST=${MN_SYNCTHING_ADVERTISE_HOST:-}
MN_SYNCTHING_API_KEY=${MN_SYNCTHING_API_KEY:-}
MN_GRPC_PORT=${MN_GRPC_PORT:-55051}
MN_GRPC_TARGET=${MN_GRPC_TARGET:-localhost:${MN_GRPC_PORT:-55051}}
MN_GRPC_ADVERTISE_PORT=${MN_GRPC_ADVERTISE_PORT:-${MN_GRPC_PORT:-55051}}
MN_NATIVE_SDK_GRPC_HOST=${MN_NATIVE_SDK_GRPC_HOST:-0.0.0.0}
MN_NATIVE_SDK_GRPC_PORT=${MN_NATIVE_SDK_GRPC_PORT:-55052}
MN_NATIVE_SDK_GRPC_ADVERTISE_HOST=${MN_NATIVE_SDK_GRPC_ADVERTISE_HOST:-${MN_NETWORK_ADVERTISE_HOST:-}}
MN_NATIVE_SDK_GRPC_ADVERTISE_PORT=${MN_NATIVE_SDK_GRPC_ADVERTISE_PORT:-${MN_NATIVE_SDK_GRPC_PORT:-55052}}
MN_NATIVE_SDK_GRPC_TARGET=${MN_NATIVE_SDK_GRPC_TARGET:-mn-native-sdk-grpc:${MN_NATIVE_SDK_GRPC_PROXY_PORT:-55052}}
MN_RESOURCE_GC_ENABLED=${MN_RESOURCE_GC_ENABLED:-true}
MN_RESOURCE_GC_INTERVAL_SECONDS=${MN_RESOURCE_GC_INTERVAL_SECONDS:-1800}
MN_RESOURCE_GC_ORPHAN_GRACE_SECONDS=${MN_RESOURCE_GC_ORPHAN_GRACE_SECONDS:-3600}
MN_RESOURCE_GC_BATCH_SIZE=${MN_RESOURCE_GC_BATCH_SIZE:-100}
MN_DOCKER_WORKER_IMAGE_CACHE_TTL_SECONDS=${MN_DOCKER_WORKER_IMAGE_CACHE_TTL_SECONDS:-604800}
MN_DOCKER_WORKER_IMAGE_CACHE_MAX_BYTES=${MN_DOCKER_WORKER_IMAGE_CACHE_MAX_BYTES:-21474836480}
MN_NATIVE_SDK_GRPC_PROXY_PORT=${MN_NATIVE_SDK_GRPC_PROXY_PORT:-55052}
MN_NATIVE_SDK_GRPC_PROXY_TARGET_HOST=${MN_NATIVE_SDK_GRPC_PROXY_TARGET_HOST:-host.containers.internal}
MN_NATIVE_SDK_GRPC_PROXY_TARGET_PORT=${MN_NATIVE_SDK_GRPC_PROXY_TARGET_PORT:-${MN_NATIVE_SDK_GRPC_PORT:-55052}}
MN_LITELLM_GATEWAY_BIND_HOST=${litellm_gateway_bind_host}
MN_LITELLM_GATEWAY_PORT=${MN_LITELLM_GATEWAY_PORT:-4000}
MN_LITELLM_GATEWAY_INTERNAL_API_BASE=${MN_LITELLM_GATEWAY_INTERNAL_API_BASE:-http://mn-litellm-proxy:4000/v1}
MN_API_HOST=${api_host}
MN_API_PORT=${MN_API_PORT:-54001}
MN_DIST_PORT=${MN_DIST_PORT:-54370}
MN_WEB_UI_HOST=${MN_WEB_UI_HOST:-localhost}
MN_WEB_UI_PORT=${MN_WEB_UI_PORT:-55173}
MN_WEB_UI_NPM_REGISTRY=${MN_WEB_UI_NPM_REGISTRY:-https://${MN_GAR_LOCATION:-$MN_DEFAULT_PYTHON_GAR_LOCATION}-npm.pkg.dev/${MN_GAR_PROJECT:-$MN_DEFAULT_CORE_GAR_PROJECT}/${MN_GAR_NPM_REPOSITORY:-$MN_DEFAULT_WEB_UI_GAR_NPM_REPOSITORY}/}
MN_WEB_UI_PACKAGE_VERSION=${MN_WEB_UI_PACKAGE_VERSION}
MN_BLUEPRINT_WEB_UI_BIND_HOST=${MN_BLUEPRINT_WEB_UI_BIND_HOST:-0.0.0.0}
MN_BLUEPRINT_WEB_UI_PUBLIC_HOST=${MN_BLUEPRINT_WEB_UI_PUBLIC_HOST:-localhost}
${runtime_port_settings}
MN_BLUEPRINT_WEB_UI_PORT_ALLOCATION_MODE=${MN_BLUEPRINT_WEB_UI_PORT_ALLOCATION_MODE:-prepublished}
MN_ENV=${MN_ENV:-prod}
MN_USE_LOCAL_SKILLS=${MN_USE_LOCAL_SKILLS}
MN_BLUEPRINT_SOURCE=${MN_BLUEPRINT_SOURCE:-github}
MN_BLUEPRINT_REPO=${MN_BLUEPRINT_REPO:-https://github.com/MirrorNeuronLab/mn-blueprints.git}
MN_BLUEPRINT_LOCAL=${MN_BLUEPRINT_LOCAL:-}
MN_BLUEPRINT_HOST_URL=${MN_BLUEPRINT_HOST_URL:-}
MN_BLUEPRINT_HOST_TOKEN_FILE=${MN_BLUEPRINT_HOST_TOKEN_FILE:-}
MN_WORKSPACE_ROOT=${MN_WORKSPACE_ROOT:-}
MN_CONNECT_URL=${MN_CONNECT_URL:-}
MN_MOTIFS_ROOT=${runtime_motifs_root}
MN_SKILLS_ROOT=${runtime_skills_root}
MN_PACKAGE_INDEX_FILE=${runtime_package_index}
MN_PIP_INDEX_URL=$(mn_python_index_url)
MN_PIP_EXTRA_INDEX_URL=${MN_PIP_EXTRA_INDEX_URL:-${MN_PYTHON_EXTRA_INDEX_URL:-https://pypi.org/simple}}
MN_SKILLS_WASM_VERSION=${SKILLS_WASM_INSTALL_VERSION:-${MN_DEFAULT_SKILLS_WASM_VERSION}}
MN_SKILLS_WASM_BASE_URL=${MN_SKILLS_WASM_BASE_URL:-https://artifactregistry.googleapis.com/download/v1/projects/${MN_GAR_PROJECT:-${MN_DEFAULT_CORE_GAR_PROJECT}}/locations/${MN_GAR_LOCATION:-${MN_DEFAULT_CORE_GAR_LOCATION}}/repositories/mirrorneuron-binaries/files/mn-skills-wasm%3A${SKILLS_WASM_INSTALL_VERSION:-${MN_DEFAULT_SKILLS_WASM_VERSION}}%3A}
MN_RUNTIME_MODULE_VERSION=${MN_RUNTIME_MODULE_VERSION:-${MN_PACKAGE_VERSION:-}}
MN_CONTEXT_MEMORY_ENABLED=${context_memory_enabled}
OTTERDESK_CONTEXT_MEMORY_ENABLED=${otterdesk_context_memory_enabled}
MN_RUNS_ROOT=${MN_RUNS_ROOT:-}
MN_DOCKER_NETWORK_MODE=${MN_DOCKER_NETWORK_MODE:-bridge}
MN_DOCKER_NETWORK_NAME=${network_name}
MN_DOCKER_NETWORK_EXTERNAL=${network_external}
MN_DOCKER_NETWORK_DRIVER=${MN_DOCKER_NETWORK_DRIVER:-bridge}
MN_DOCKER_NETWORK_ATTACHABLE=${MN_DOCKER_NETWORK_ATTACHABLE:-false}
MN_DOCKER_WORKER_ENABLED=${MN_DOCKER_WORKER_ENABLED:-1}
MN_NODE_ALIAS=${MN_NODE_ALIAS:-}
MN_NODE_NAME=${MN_NODE_NAME:-}
MN_NODE_ROLE=${MN_NODE_ROLE:-runtime}
MN_CLUSTER_NODES=${MN_CLUSTER_NODES:-}
MN_NETWORK_JOIN_TOKEN=${network_token}
MN_REDIS_PASSWORD=${redis_password}
MN_REDIS_URL=${MN_REDIS_URL:-redis://:${redis_password}@redis:6379/0}
MN_REDIS_HA_MODE=${MN_REDIS_HA_MODE:-single}
MN_REDIS_SENTINELS=${MN_REDIS_SENTINELS:-}
MN_REDIS_SENTINEL_MASTER=${MN_REDIS_SENTINEL_MASTER:-mirror-neuron}
MN_REDIS_SENTINEL_HOST_MAP=${MN_REDIS_SENTINEL_HOST_MAP:-}
MN_REDIS_DB=${MN_REDIS_DB:-0}
MN_REDIS_USERNAME=${MN_REDIS_USERNAME:-}
MN_REDIS_SENTINEL_USERNAME=${MN_REDIS_SENTINEL_USERNAME:-}
MN_REDIS_SENTINEL_PASSWORD=${MN_REDIS_SENTINEL_PASSWORD:-${redis_password}}
MN_REDIS_WAIT_REPLICAS=${MN_REDIS_WAIT_REPLICAS:-0}
MN_REDIS_WAIT_TIMEOUT_MS=${MN_REDIS_WAIT_TIMEOUT_MS:-100}
MN_REDIS_RECONNECT_ATTEMPTS=${MN_REDIS_RECONNECT_ATTEMPTS:-10}
MN_REDIS_RECONNECT_BACKOFF_MS=${MN_REDIS_RECONNECT_BACKOFF_MS:-250}
MN_REDIS_RECONNECT_MAX_BACKOFF_MS=${MN_REDIS_RECONNECT_MAX_BACKOFF_MS:-2000}
ERL_EPMD_ADDRESS=${ERL_EPMD_ADDRESS:-0.0.0.0}
ERL_AFLAGS=${ERL_AFLAGS:--kernel inet_dist_listen_min ${MN_DIST_PORT:-54370} inet_dist_listen_max ${MN_DIST_PORT:-54370}}
$(mn_openshell_plugin_env)
MN_SYNCTHING_UID=${MN_SYNCTHING_UID}
MN_SYNCTHING_GID=${MN_SYNCTHING_GID}
PODMAN_HOST_SOCKET=${PODMAN_HOST_SOCKET}
COMPOSE_PARALLEL_LIMIT=${COMPOSE_PARALLEL_LIMIT:-1}
MN_COOKIE=${mn_cookie}
MN_GRPC_AUTH_TOKEN=${grpc_auth_token}
MN_GRPC_ADMIN_TOKEN=${grpc_admin_token}
EOF
    chmod 600 "$RUNTIME_COMPOSE_ENV" 2>/dev/null || true
  }

  if [ "$MN_RUNTIME_ONLY" = "Y" ]; then
    for arg in "${MN_INSTALL_ARGS[@]:-}"; do
      case "$arg" in
      --cli | --api | --web-ui)
        print_error "${arg} conflicts with --runtime-only."
        return 1
        ;;
      esac
    done
    INSTALL_CLI="N"
    INSTALL_API="N"
    INSTALL_WEB_UI="N"
    NON_INTERACTIVE="Y"
  fi
  mn_prepare_installer_paths
  print_header

  if [ "$NON_INTERACTIVE" != "Y" ]; then
    printf '\nChoose components. Press Enter to accept each default.\n' >&3
    INSTALL_WEB_UI=$(ask "Install the Web UI?" "$INSTALL_WEB_UI")
    INSTALL_REDIS=$(ask "Enable Redis?" "$INSTALL_REDIS")
    INSTALL_CONTEXT_ENGINE=$(ask "Enable the Membrane context engine?" "$INSTALL_CONTEXT_ENGINE")
    INSTALL_CLI=$(ask "Install the CLI?" "$INSTALL_CLI")
    INSTALL_API=$(ask "Install the API?" "$INSTALL_API")
    START_NOW=$(ask "Start the runtime after installation?" "$START_NOW")
    echo "" >&3
  fi

  validate_selections

  if [ "$MN_EXISTING_INSTALL" = "Y" ]; then
    if [ "$MN_INSTALL_RESET" = "Y" ]; then
      REINSTALL="Y"
    else
      print_step "Refreshing the existing installation."
      REINSTALL=$(ask "Reinstall the existing installation?" "$REINSTALL")
    fi
    if [ "$REINSTALL" = "N" ]; then
      print_warning "Installation cancelled."
      exit 0
    fi
  fi

  mn_print_install_summary
  mn_report_system
  require_cmd curl
  mn_binary_begin_install || return 1
  mn_install_client_stage
  mn_begin_runtime_install || return 1
  # Blueprint skill dependencies resolve from this index at runtime.
  mn_ensure_python_package_index_file
  MN_BINARY_OLD_IMAGE="$(podman image inspect --format '{{.Id}}' mirror-neuron-core:latest 2>/dev/null || true)"

  print_step "Installing MirrorNeuron Core ${CORE_INSTALL_VERSION}"
  (MN_CORE_STAGE_ONLY=Y INSTALL_METADATA_FILE="$MN_BINARY_BACKUP/install_metadata.json" install_core_from_release) &
  spinner $! "Installing Core runtime"
  MN_BINARY_IMAGE="$(core_gar_image_for_tag "$CORE_RELEASE_TAG")"
  mkdir -p "$INSTALL_DIR/runtime-releases"
  MN_BINARY_SDK_GENERATION="$(mktemp -d "$INSTALL_DIR/runtime-releases/runtime.XXXXXXXX")" || return 1
  mn_run_logged "Preparing container SDK release" mn_prepare_container_sdk "$MN_BINARY_IMAGE" "$MN_BINARY_SDK_GENERATION" "$MN_BINARY_BACKUP/sdk" || return 1
  # Cache npm assets without switching the active site during preflight.
  (MN_WEB_UI_PYTHON=mn_binary_python MN_WEB_UI_STAGE_ONLY=Y mn_install_web_package "${MN_WEB_UI_DIST_DIR:-}") || return 1
  mn_binary_activate_install || return 1
  podman image tag "$(core_gar_image_for_tag "$CORE_RELEASE_TAG")" mirror-neuron-core:latest
  cp "$MN_BINARY_BACKUP/install_metadata.json" "$INSTALL_METADATA_FILE"
  print_step "Writing Compose runtime configuration"
  write_runtime_compose_files

  print_step "Activating container SDK ${SDK_INSTALL_VERSION}"
  ln -s "runtime-releases/${MN_BINARY_SDK_GENERATION##*/}/venv" "$VENV_DIR" || return 1
  MN_WEB_UI_PYTHON=mn_binary_python mn_install_web_package "${MN_WEB_UI_DIST_DIR:-}" || return 1
  mn_install_container_runtime_launchers "$MN_BINARY_BACKUP/sdk" || return 1
  function runtime_compose() {
    MN_HOME="$INSTALL_DIR" "$BIN_DIR/mn-runtime" compose -- "$@"
  }
  if [ "$START_NOW" = Y ] && [ "$(uname -s)" = Linux ] && [ -d /run/systemd/system ]; then
    function mn_start_installed_runtime() { mn_start_boot_service; }
  fi

  print_detail "SDK ${SDK_INSTALL_VERSION}; CLI ${CLI_INSTALL_VERSION}; API ${API_INSTALL_VERSION}; Web UI ${WEB_UI_INSTALL_VERSION}"
  if [ "$INSTALL_CLI" = "Y" ]; then
    print_detail "CLI: mn"
  fi
  if [ "$INSTALL_API" = "Y" ]; then
    print_detail "API: mn-api"
  fi
  mn_finish_runtime_install
  mn_binary_install_exit
  mn_print_install_complete
}

function mn_configure_install_mode() {
  if [ "$MN_INSTALL_MODE" != binary ]; then
    print_error "Unknown release mode '$MN_INSTALL_MODE'. Use install_dev.sh for source installations."
    return 1
  fi
  MN_INSTALL_SOURCE_LABEL="released packages"
  export MN_ENV=prod MN_USE_LOCAL_SKILLS=0
  local arg
  for arg in ${MN_INSTALL_ARGS[@]+"${MN_INSTALL_ARGS[@]}"}; do
    case "$arg" in
    --build-*)
      print_error "$arg is a source-build option. Use install_dev.sh."
      return 1
      ;;
    --clear-models)
      print_error "--clear-models is available in install_dev.sh."
      return 1
      ;;
    esac
  done
}

# Source installations supply their own preflight before destructive reset work.
function mn_preflight_reset() { :; }

function mn_install_runtime() {
  run_install_binary "$@"
}

# Catalog selection is independent of component installation/source modes.
function mn_configure_blueprint_catalog() {
  local default=local value
  if [ "$MN_INSTALL_MODE" = binary ]; then
    default=github
    export MN_BLUEPRINT_HOST_URL="${MN_BLUEPRINT_HOST_URL:-$MN_DEFAULT_BLUEPRINT_HOST_URL}"
  fi
  export MN_BLUEPRINT_SOURCE="${MN_BLUEPRINT_SOURCE:-$default}"
  case "$MN_BLUEPRINT_SOURCE" in
  github | local) ;;
  host)
    if [ "$MN_INSTALL_MODE" != binary ]; then
      print_error "--catalog host is available only in the production release installer."
      return 1
    fi
    export MN_BLUEPRINT_HOST_URL="${MN_BLUEPRINT_HOST_URL:-$MN_DEFAULT_BLUEPRINT_HOST_URL}"
    if [ "$MN_INSTALL_HELP_REQUESTED" != Y ]; then
      case "${MN_BLUEPRINT_HOST_URL:-}" in
      https://*) ;;
      *)
        print_error "Set MN_BLUEPRINT_HOST_URL to the HTTPS hosted catalog service URL."
        return 1
        ;;
      esac
    fi
    ;;
  *)
    print_error "--catalog must be github, local, or host."
    return 1
    ;;
  esac
  export MN_BLUEPRINT_REPO="${MN_BLUEPRINT_REPO:-https://github.com/MirrorNeuronLab/mn-blueprints.git}"
  if [ "$MN_BLUEPRINT_SOURCE" = local ]; then
    local catalog_home="${MN_HOME:-$HOME/.mn}"
    if [ "$MN_INSTALL_MODE" = binary ] && [ "$MN_RUNTIME_ONLY" = Y ]; then catalog_home="${MN_HOME:-$HOME/.mn-runtime}"; fi
    export MN_BLUEPRINT_LOCAL="${MN_BLUEPRINT_LOCAL:-$catalog_home/blueprints}"
  fi
  for value in "$MN_BLUEPRINT_SOURCE" "$MN_BLUEPRINT_REPO" "${MN_BLUEPRINT_LOCAL:-}" "${MN_BLUEPRINT_HOST_URL:-}" "${MN_BLUEPRINT_HOST_TOKEN_FILE:-}"; do
    case "$value" in
    *$'\n'* | *$'\r'*)
      print_error "Blueprint catalog settings must fit on one line."
      return 1
      ;;
    esac
  done
}

function mn_prepare_blueprint_host_token() {
  [ "${MN_BLUEPRINT_SOURCE:-}" = host ] || return 0
  [ -z "${MN_BLUEPRINT_HOST_TOKEN_FILE:-}" ] || return 0
  local directory=$1 file staged
  file="$directory/blueprint-host.token"
  mkdir -p "$directory"
  if [ -L "$file" ] || { [ -e "$file" ] && [ ! -f "$file" ]; }; then
    print_error "Expected the hosted catalog token path to be a regular file: $file"
    return 1
  fi
  staged="$(
    umask 077
    mktemp "$file.XXXXXXXX"
  )" || return 1
  if ! printf '%s\n' "$MN_DEFAULT_BLUEPRINT_HOST_TOKEN" >"$staged" || ! chmod 600 "$staged" || ! mv "$staged" "$file"; then
    rm -f "$staged"
    print_error "Could not prepare the hosted catalog token file."
    return 1
  fi
  export MN_BLUEPRINT_HOST_TOKEN_FILE="$file"
}

function mn_persist_blueprint_catalog() {
  local file=$1
  mn_prepare_blueprint_host_token "$(dirname "$file")"
  (
    umask 077
    cat >"$file.tmp.$$" <<EOF
MN_ENV=${MN_ENV:-dev}
MN_BLUEPRINT_SOURCE=${MN_BLUEPRINT_SOURCE}
MN_BLUEPRINT_REPO=${MN_BLUEPRINT_REPO}
MN_BLUEPRINT_LOCAL=${MN_BLUEPRINT_LOCAL:-}
MN_BLUEPRINT_HOST_URL=${MN_BLUEPRINT_HOST_URL:-}
MN_BLUEPRINT_HOST_TOKEN_FILE=${MN_BLUEPRINT_HOST_TOKEN_FILE:-}
EOF
    mv "$file.tmp.$$" "$file"
  )
}

function mn_install_main() {
  # Reset may need sudo before dispatching to an install mode.
  NON_INTERACTIVE=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
    --yes | -y) NON_INTERACTIVE="Y" ;;
    --interactive) NON_INTERACTIVE="N" ;;
    --mode)
      shift
      if [ "$#" -eq 0 ]; then
        echo "$MN_INSTALL_SCRIPT_NAME: --mode requires a value." >&3
        print_unified_usage
        exit 1
      fi
      MN_INSTALL_MODE="$1"
      MN_INSTALL_MODE_EXPLICIT="Y"
      ;;
    --mode=*)
      MN_INSTALL_MODE="${1#*=}"
      MN_INSTALL_MODE_EXPLICIT="Y"
      ;;
    --version)
      shift
      if [ "$#" -eq 0 ]; then
        echo "$MN_INSTALL_SCRIPT_NAME: --version requires a release tag such as ${MN_DEFAULT_INSTALL_VERSION}." >&3
        print_unified_usage
        exit 1
      fi
      MN_INSTALL_VERSION="$1"
      ;;
    --version=*)
      MN_INSTALL_VERSION="${1#*=}"
      ;;
    -h | --help)
      MN_INSTALL_HELP_REQUESTED="Y"
      ;;
    --help-all)
      MN_INSTALL_HELP_REQUESTED="Y"
      MN_INSTALL_HELP_ALL="Y"
      ;;
    -v | --verbose)
      MN_INSTALL_VERBOSE="Y"
      ;;
    --reset)
      MN_INSTALL_RESET="Y"
      ;;
    --detect-only)
      MN_INSTALL_DETECT_ONLY="Y"
      ;;
    --start-podman | --start-docker)
      # Accept the legacy spelling for scripts that start the selected engine.
      MN_INSTALL_START_PODMAN="Y"
      ;;
    --no-runtime)
      MN_NO_RUNTIME="Y"
      ;;
    --runtime-only)
      MN_RUNTIME_ONLY="Y"
      ;;
    --catalog | --blueprint-source)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        print_error "$1 requires github, local, or host."
        exit 1
      fi
      shift
      export MN_BLUEPRINT_SOURCE="$1"
      ;;
    --catalog=* | --blueprint-source=*)
      export MN_BLUEPRINT_SOURCE="${1#*=}"
      ;;
    *)
      MN_INSTALL_ARGS+=("$1")
      ;;
    esac
    shift
  done

  if [ "$MN_NO_RUNTIME" = "Y" ] && [ "$MN_RUNTIME_ONLY" = "Y" ]; then
    printf 'error: --no-runtime and --runtime-only cannot be combined.\n' >&3
    exit 1
  fi
  mn_configure_blueprint_catalog
  mn_configure_install_mode
  if [ "$MN_NO_RUNTIME" = Y ]; then
    MN_INSTALL_ROLE=client
    export MN_HOME="${MN_HOME:-${HOME}/.mn}"
  elif [ "$MN_RUNTIME_ONLY" = Y ]; then
    MN_INSTALL_ROLE=runtime
    export MN_HOME="${MN_HOME:-${HOME}/.mn-runtime}"
  fi
  export MN_INSTALL_ROLE

  if [ "$MN_INSTALL_START_PODMAN" = "Y" ]; then
    if [ "$MN_INSTALL_MODE_EXPLICIT" = "Y" ] || [ -n "$MN_INSTALL_VERSION" ] || [ -n "$NON_INTERACTIVE" ] ||
      [ "$MN_INSTALL_DETECT_ONLY" = "Y" ] || [ "$MN_INSTALL_RESET" = "Y" ] ||
      [ "$MN_NO_RUNTIME" = "Y" ] || [ "$MN_RUNTIME_ONLY" = "Y" ] || [ "${#MN_INSTALL_ARGS[@]}" -ne 0 ]; then
      printf 'error: --start-podman cannot be combined with detection or installation options.\n' >&3
      exit 1
    fi
    if [ "$MN_INSTALL_HELP_REQUESTED" = "Y" ]; then
      print_unified_usage
      exit 0
    fi
    mn_start_podman
    exit 0
  fi

  if [ "$MN_INSTALL_DETECT_ONLY" = "Y" ]; then
    if [ "$MN_INSTALL_MODE_EXPLICIT" = "Y" ] || [ -n "$MN_INSTALL_VERSION" ] || [ -n "$NON_INTERACTIVE" ] ||
      [ "$MN_INSTALL_HELP_REQUESTED" = "Y" ] || [ "$MN_INSTALL_VERBOSE" = "Y" ] ||
      [ "$MN_INSTALL_RESET" = "Y" ] ||
      [ "${#MN_INSTALL_ARGS[@]}" -ne 0 ]; then
      echo "$MN_INSTALL_SCRIPT_NAME: --detect-only cannot be combined with installation options." >&3
      exit 1
    fi
    mn_detect_runtime
    exit 0
  fi

  # With no explicit prompt flag, keep component defaults but allow terminal sudo.
  # A streamed installer can have redirected stdin and a terminal on stderr.
  MN_PODMAN_SUDO_NON_INTERACTIVE="${NON_INTERACTIVE:-Y}"
  if [ -z "$NON_INTERACTIVE" ] && { [ -t 0 ] || [ -t 2 ]; }; then
    MN_PODMAN_SUDO_NON_INTERACTIVE=N
  fi
  NON_INTERACTIVE="${NON_INTERACTIVE:-Y}"

  if [ -n "$MN_INSTALL_VERSION" ]; then
    mn_validate_version_tag_or_exit "$MN_INSTALL_VERSION"
  fi

  if [ "$MN_INSTALL_HELP_REQUESTED" = "Y" ]; then
    if [ "$MN_INSTALL_HELP_ALL" = "Y" ]; then
      print_extended_usage
      MN_INSTALL_ARGS+=("--help")
    elif [ "$MN_NO_RUNTIME" = "Y" ]; then
      print_unified_usage
      exit 0
    elif [ "$MN_INSTALL_MODE_EXPLICIT" = "Y" ]; then
      MN_INSTALL_ARGS+=("--help")
    else
      print_unified_usage
      exit 0
    fi
  fi

  export MN_INSTALL_VERSION
  export MN_HOME="${MN_HOME:-${HOME}/.mn}"

  if [ "$MN_INSTALL_HELP_REQUESTED" != "Y" ]; then
    MN_EXISTING_ROLE=""
    if [ -f "$MN_HOME/install_metadata.json" ]; then
      MN_EXISTING_ROLE="$(sed -n 's/.*"install_role"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$MN_HOME/install_metadata.json" | head -n 1)"
      MN_EXISTING_ROLE="${MN_EXISTING_ROLE:-full}"
    elif [ -e "$MN_HOME/docker-compose.yml" ] || [ -e "$MN_HOME/docker-compose.env" ]; then
      MN_EXISTING_ROLE="full"
    fi
    if [ -n "$MN_EXISTING_ROLE" ] && [ "$MN_EXISTING_ROLE" != "$MN_INSTALL_ROLE" ]; then
      printf 'error: MN_HOME contains a %s installation. Use its existing role flag to reinstall. Choose an empty directory for MN_HOME to install %s mode.\n' "$MN_EXISTING_ROLE" "$MN_INSTALL_ROLE" >&3
      exit 1
    fi
  fi

  # Preserve the last configured identity before any mode rewrites Compose env.
  # The CLI validates it against its persistent record and running Core before start.
  if [ "$MN_INSTALL_RESET" != "Y" ] && [ -z "${MN_NODE_NAME:-}" ] && [ -f "${MN_HOME}/docker-compose.env" ]; then
    MN_NODE_NAME="$(sed -n 's/^MN_NODE_NAME=//p' "${MN_HOME}/docker-compose.env" | head -n 1)"
    if [ "$MN_NODE_NAME" = "nonode@nohost" ]; then MN_NODE_NAME=""; fi
    export MN_NODE_NAME
  fi

  # Ordinary installers and CLI starts share the same lock as reset. The owner
  # stamp remains outside MN_HOME so deleting that tree cannot release the fence.
  if [ "$MN_INSTALL_HELP_REQUESTED" != "Y" ] && { [ "$MN_INSTALL_RESET" != "Y" ] || [ "$MN_NO_RUNTIME" = "Y" ]; }; then
    mkdir -p "$(dirname "$MN_HOME")"
    MN_RUNTIME_LIFECYCLE_LOCK="$(cd "$(dirname "$MN_HOME")" && pwd -P)/.$(basename "$MN_HOME").lifecycle.lock"
    mn_reset_acquire_lock_directory "$MN_RUNTIME_LIFECYCLE_LOCK"
    MN_RESET_OWNER_PID="$$"
    MN_INSTALL_OWNER_PID="$$"
    export MN_INSTALL_OWNER_PID
    trap mn_reset_release_lock EXIT
  fi

  if [ "$MN_NO_RUNTIME" = Y ] && [ "$MN_INSTALL_HELP_REQUESTED" != Y ]; then
    mn_install_client ${MN_INSTALL_ARGS[@]+"${MN_INSTALL_ARGS[@]}"}
    exit
  fi

  if [ "$MN_INSTALL_RESET" = "Y" ] && [ "$MN_INSTALL_HELP_REQUESTED" != "Y" ] && [ "$MN_NO_RUNTIME" != "Y" ]; then
    mn_reset_install_state
    mn_reset_drop_conflicting_install_args
  fi
  mn_install_runtime ${MN_INSTALL_ARGS[@]+"${MN_INSTALL_ARGS[@]}"}
}

if [[ "${BASH_SOURCE[0]:-$0}" = "$0" ]]; then
  mn_install_main "$@"
fi
