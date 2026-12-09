#!/usr/bin/env bash
# Shared steps for GAR generic packages. One release is one package version.
# Every file ships with FILE.sha256, which install.sh and the runtime verify.
# Callers source release/commands.sh first, for sha256_file.

generic_download_url() {
  local project=$1 location=$2 repository=$3 package=$4 version=$5 file=$6
  printf 'https://artifactregistry.googleapis.com/download/v1/projects/%s/locations/%s/repositories/%s/files/%s%%3A%s%%3A%s:download?alt=media\n' \
    "$project" "$location" "$repository" "$package" "$version" "$file"
}

# Write FILE.sha256 next to each named file in DIR.
generic_write_checksums() {
  local dir=$1 file
  shift
  for file in "$@"; do (cd "$dir" && sha256_file "$file" >"$file.sha256"); done
}

# Check that every payload file in DIR matches its .sha256 and that nothing is missing.
generic_verify_dir() {
  local dir=$1 path file expected actual
  for path in "$dir"/*; do
    file=${path##*/}
    case "$file" in *.sha256) continue ;; esac
    [ -f "$path.sha256" ] || {
      echo "Missing checksum for $file" >&2
      return 1
    }
    expected=$(awk 'NR==1 {print $1}' "$path.sha256")
    actual=$(sha256_file "$path")
    [[ "$expected" =~ ^[0-9a-f]{64}$ && "${actual%% *}" = "$expected" ]] || {
      echo "Invalid checksum for $file" >&2
      return 1
    }
  done
}

# Upload DIR as PACKAGE@VERSION, then download every file again and compare bytes.
# --skip-existing makes retries safe; the comparison catches a different earlier upload.
generic_upload_and_verify() {
  local project=$1 location=$2 repository=$3 package=$4 version=$5 dir=$6
  local gcloud=${MN_GCLOUD_BIN:-gcloud} download path
  generic_verify_dir "$dir" || return 1
  "$gcloud" artifacts generic upload --project="$project" --location="$location" --repository="$repository" \
    --package="$package" --version="$version" --source-directory="$dir" --skip-existing || return 1
  download=$(mktemp "${TMPDIR:-/tmp}/mn-generic-download.XXXXXXXX")
  for path in "$dir"/*; do
    curl --proto '=https' --proto-redir '=https' --retry 3 --retry-all-errors -fsSL \
      "$(generic_download_url "$project" "$location" "$repository" "$package" "$version" "${path##*/}")" -o "$download" || {
      rm -f "$download"
      return 1
    }
    cmp -s "$path" "$download" || {
      rm -f "$download"
      echo "Published bytes differ for $package $version ${path##*/}" >&2
      return 1
    }
  done
  rm -f "$download"
}
