#!/usr/bin/env bash

validate_qemu_mode() {
  case "$1" in
  auto | always | never) ;;
  *) die "QEMU mode must be auto, always, or never; got '$1'." ;;
  esac
}

needs_amd64_emulation() {
  local platforms="$1" mode="$2" host_arch="$3"
  platforms="${platforms//[[:space:]]/}"
  case ",$platforms," in
  *,linux/amd64,*) ;;
  *) return 1 ;;
  esac

  case "$mode" in
  always) return 0 ;;
  auto) [[ "$host_arch" == arm64 || "$host_arch" == aarch64 ]] ;;
  *) return 1 ;;
  esac
}

configure_amd64_emulation() {
  local component="$1" host_arch="$2" docker="$3" image="$4"
  log "Configuring amd64 QEMU emulation for ${component} release build on ${host_arch}."
  run_or_echo "$docker" run --privileged --rm "$image" --install amd64
}

validate_container_engine() {
  case "$1" in
  podman | docker) ;;
  *) die "Container engine must be podman or docker; got '$1'." ;;
  esac
}

# Build a multi-architecture manifest list with Podman and push it to each
# image reference. The Podman machine's QEMU handles foreign platforms.
#   publish_with_podman LOCAL_MANIFEST REGISTRY "REF..." BUILD_ARG...
publish_with_podman() {
  local manifest="$1" registry="$2" refs="$3" ref
  shift 3
  if [ "$APPLY" != "Y" ]; then
    run_or_echo podman build --manifest "$manifest" "$@"
    for ref in $refs; do
      run_or_echo podman manifest push --all "$manifest" "docker://${ref}"
    done
    return
  fi
  command_exists podman || die "podman was not found."
  podman info >/dev/null 2>&1 ||
    die "Podman is not running. Start it with: podman machine start"
  # Podman appends to an existing manifest list, so start with a new one.
  if podman manifest exists "$manifest"; then
    podman manifest rm "$manifest" >/dev/null
  fi
  podman build --manifest "$manifest" "$@"
  (
    # A private auth file keeps the GAR token out of the user's Podman config.
    authdir="$(mktemp -d "${TMPDIR:-/tmp}/mn-podman-auth.XXXXXX")"
    trap 'rm -rf "$authdir"' EXIT
    printf '{"auths":{}}\n' >"$authdir/auth.json"
    "$GCLOUD_BIN" auth print-access-token |
      podman login --authfile "$authdir/auth.json" --username oauth2accesstoken \
        --password-stdin "$registry" >/dev/null
    for ref in $refs; do
      podman manifest push --authfile "$authdir/auth.json" --all "$manifest" "docker://${ref}"
    done
  )
}
