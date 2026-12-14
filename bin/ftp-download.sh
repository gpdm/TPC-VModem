#!/usr/bin/env bash
# TPC VModem, VISP FTP repository downloader.

set -euo pipefail
export LC_ALL=C
umask 022

CONFIG_DIR=/opt/vmodem/etc/ftp-download
PUB_DIR=/opt/vmodem/var/ftp/pub
SOURCES_FILE="$CONFIG_DIR/sources.conf"
FILES_FILE="$CONFIG_DIR/files.conf"
REFRESH=no
TMP_FILE=

declare -A URLS DIGESTS FILES
DESTINATIONS=()

die () {
  echo "ERROR: $*" >&2
  exit 1
}

usage () {
  cat <<'USAGE'
Usage: ftp-download [--refresh | --no-refresh]
       ftp-download --help

  --refresh      Download all mapped files again.
  --no-refresh   Reuse verified files; download missing or invalid ones (default).
USAGE
}

parse_args () {
  case "$#" in
    0) ;;
    1) case "$1" in
         --refresh) REFRESH=yes ;;
         --no-refresh) REFRESH=no ;;
         -h|--help) usage; exit 0 ;;
         *) die "unknown option: $1" ;;
       esac ;;
    *) die 'expected at most one option' ;;
  esac
}

# Read the same six-column source format used by TPC-mwbrowser.
load_sources () {
  local line id name url digest ver lic
  [ -r "$SOURCES_FILE" ] || die "cannot read $SOURCES_FILE"

  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|\#*) continue ;; esac
    [[ "$line" =~ ^[^\|]+\|[^\|]+\|[^\|]+\|[^\|]+\|[^\|]+\|[^\|]+$ ]] || die "invalid source row: $line"
    IFS='|' read -r id name url digest ver lic <<< "$line"
    [[ "$id" =~ ^[a-z][a-z0-9_]*$ ]] || die "invalid component ID: $id"
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid filename: $name"
    case "$url" in https://*|http://*|ftp://*) ;; *) die "invalid URL for $id" ;; esac
    [[ "$digest" =~ ^[0-9a-f]{64}$ || "$digest" =~ ^sha1:[0-9a-f]{40}$ ]] || die "invalid checksum for $id"
    [[ ! ${URLS[$id]+set} ]] || die "duplicate component: $id"
    URLS[$id]="$url"
    DIGESTS[$id]="$digest"
  done < "$SOURCES_FILE"
}

# Read destination paths relative to pub, preserving configuration order.
load_files () {
  local line file id
  [ -r "$FILES_FILE" ] || die "cannot read $FILES_FILE"

  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|\#*) continue ;; esac
    [[ "$line" =~ ^[^\|]+\|[^\|]+$ ]] || die "invalid file row: $line"
    IFS='|' read -r file id <<< "$line"
    [[ "$file" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ ]] || die "invalid destination: $file"
    case "/$file/" in */../*|*/./*) die "invalid destination: $file" ;; esac
    [[ "$id" =~ ^[a-z][a-z0-9_]*$ ]] || die "invalid component ID: $id"
    [[ ${URLS[$id]+set} ]] || die "unknown component: $id"
    [[ ! ${FILES[$file]+set} ]] || die "duplicate destination: $file"
    FILES[$file]="$id"
    DESTINATIONS+=("$file")
  done < "$FILES_FILE"
}

check_digest () {
  local file="$1" digest="$2" actual
  if [[ "$digest" == sha1:* ]]; then
    actual="$(sha1sum < "$file")" || return 1
    digest="${digest#sha1:}"
  else
    actual="$(sha256sum < "$file")" || return 1
  fi
  [[ "${actual%% *}" == "$digest" ]]
}

# Download beside the destination, verify, then publish by atomic rename.
fetch () {
  local file="$1" id="$2" dst="$PUB_DIR/$1" dir
  dir="$(dirname -- "$dst")"
  [[ "$(realpath -m -- "$dst")" == "$PUB_DIR/"* ]] || die "destination outside pub: $file"
  [[ ! -L "$dst" ]] || die "destination is a symbolic link: $file"
  if [[ -e "$dst" && ! -f "$dst" ]]; then
    die "destination is not a regular file: $file"
  fi

  if [[ "$REFRESH" == no && -f "$dst" ]]; then
    if check_digest "$dst" "${DIGESTS[$id]}"; then
      echo "skip  : $file (checksum OK)"
      return
    fi
    echo "retry : $file (invalid or outdated)"
  fi

  mkdir -p -- "$dir"
  TMP_FILE="$(mktemp "$dir/.download.XXXXXX")"
  echo "fetch : ${URLS[$id]}"
  curl -fsSL --retry 2 --proto '=http,https,ftp' --proto-redir '=http,https,ftp' -o "$TMP_FILE" "${URLS[$id]}" || die "download failed: $file"
  check_digest "$TMP_FILE" "${DIGESTS[$id]}" || die "checksum mismatch: $file"
  chmod 644 -- "$TMP_FILE"
  mv -fT -- "$TMP_FILE" "$dst"
  TMP_FILE=
  echo "saved : $file (checksum OK)"
}

cleanup () {
  if [[ -n "$TMP_FILE" ]]; then
    rm -f -- "$TMP_FILE"
  fi
}

main () {
  local tool file
  parse_args "$@"
  for tool in curl sha256sum sha1sum realpath mktemp; do
    command -v "$tool" >/dev/null || die "required tool missing: $tool"
  done
  load_sources
  load_files
  [[ -d "$PUB_DIR" ]] || die "FTP pub directory missing: $PUB_DIR"
  PUB_DIR="$(realpath -- "$PUB_DIR")"
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  for file in "${DESTINATIONS[@]}"; do
    fetch "$file" "${FILES[$file]}"
  done
  echo 'FTP repository update complete.'
}

main "$@"
