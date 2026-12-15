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
UPDATE_CHECKSUMS=no
TMP_FILE=
TMP_CONFIG=

declare -A URLS DIGESTS FILES
DESTINATIONS=()

die () {
  echo "ERROR: $*" >&2
  exit 1
}

usage () {
  cat <<'USAGE'
Usage: ftp-download.sh [--refresh | --no-refresh] [--update-checksums]
       ftp-download.sh --help

  --refresh      Download all mapped files again.
  --no-refresh   Reuse verified files; download missing or invalid ones (default).
  --update-checksums  Recalculate SHA256 pins for freshly downloaded files.
                      Combine with --refresh to recalculate all pins.
USAGE
}

parse_args () {
  local refresh_option=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --refresh|--no-refresh)
        [ -z "$refresh_option" ] || die 'conflicting refresh options'
        refresh_option="$1"
        if [[ "$1" == --refresh ]]; then REFRESH=yes; else REFRESH=no; fi
        ;;
      --update-checksums) UPDATE_CHECKSUMS=yes ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown option: $1" ;;
    esac
    shift
  done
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
    [[ "$digest" =~ ^[0-9a-f]{64}$ || "$digest" =~ ^sha1:[0-9a-f]{40}$ || "$digest" == CHECKSUM_REQUIRED ]] || die "invalid checksum for $id"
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

# Save a SHA256 pin for the selected source, preserving other source rows.
update_checksum () {
  local id="$1" digest="$2"
  TMP_CONFIG="$(mktemp "$CONFIG_DIR/.sources.XXXXXX")" || return 1
  awk -F '|' -v OFS='|' -v id="$id" -v digest="$digest" '
    $1 == id { $4 = digest; changed++ }
    { print }
    END { if (changed != 1) exit 1 }
  ' "$SOURCES_FILE" > "$TMP_CONFIG" || return 1
  chmod --reference="$SOURCES_FILE" "$TMP_CONFIG" || return 1
  chown --reference="$SOURCES_FILE" "$TMP_CONFIG" || return 1
  mv -fT -- "$TMP_CONFIG" "$SOURCES_FILE" || return 1
  TMP_CONFIG=
  DIGESTS[$id]="$digest"
}

# Reject empty downloads and obvious invalid ZIP or EXE files.
check_new_file () {
  local file="$1" name="$2" magic
  [ -s "$file" ] || return 1
  magic="$(od -An -tx1 -N4 "$file" | tr -d ' \n')" || return 1
  case "${name,,}" in
    *.zip) [[ "$magic" == 504b0304 || "$magic" == 504b0506 || "$magic" == 504b0708 ]] ;;
    *.exe) [[ "$magic" == 4d5a* || "$magic" == 5a4d* ]] ;;
    *) return 0 ;;
  esac
}

# Download beside the destination, verify, then publish by atomic rename.
fetch () {
  local file="$1" id="$2" dst="$PUB_DIR/$1" dir digest actual
  dir="$(dirname -- "$dst")"
  [[ "$(realpath -m -- "$dst")" == "$PUB_DIR/"* ]] || die "destination outside pub: $file"
  [[ ! -L "$dst" ]] || die "destination is a symbolic link: $file"
  if [[ -e "$dst" && ! -f "$dst" ]]; then
    die "destination is not a regular file: $file"
  fi

  digest="${DIGESTS[$id]}"
  if [[ "$digest" == CHECKSUM_REQUIRED && "$UPDATE_CHECKSUMS" == no ]]; then
    echo "skip  : $file (checksum required; use --update-checksums)" >&2
    return 2
  fi

  if [[ "$digest" != CHECKSUM_REQUIRED && "$REFRESH" == no && -f "$dst" ]]; then
    if check_digest "$dst" "${DIGESTS[$id]}"; then
      echo "skip  : $file (checksum OK)"
      return
    fi
    echo "retry : $file (invalid or outdated)"
  fi

  mkdir -p -- "$dir" || return 1
  TMP_FILE="$(mktemp "$dir/.download.XXXXXX")" || return 1
  echo "fetch : ${URLS[$id]}"
  curl -fsSL --retry 2 --proto '=http,https,ftp' --proto-redir '=http,https,ftp' -o "$TMP_FILE" "${URLS[$id]}" || { echo "ERROR: download failed: $file" >&2; return 1; }
  check_new_file "$TMP_FILE" "$file" || { echo "ERROR: unexpected file format or empty download: $file" >&2; return 1; }
  chmod 644 -- "$TMP_FILE" || return 1

  if [[ "$UPDATE_CHECKSUMS" == yes ]]; then
    actual="$(sha256sum < "$TMP_FILE")" || return 1
    actual="${actual%% *}"
    if [[ "$actual" != "$digest" ]]; then
      update_checksum "$id" "$actual" || { echo "ERROR: cannot save checksum for $id" >&2; return 1; }
      if [[ "$digest" == CHECKSUM_REQUIRED ]]; then
        echo "pin   : $id ($actual)"
      else
        echo "update: $id ($digest -> $actual)"
      fi
    fi
  else
    check_digest "$TMP_FILE" "$digest" || { echo "ERROR: checksum mismatch: $file" >&2; return 1; }
  fi
  mv -fT -- "$TMP_FILE" "$dst" || return 1
  TMP_FILE=
  echo "saved : $file (checksum OK)"
}

cleanup () {
  if [[ -n "$TMP_FILE" ]]; then
    rm -f -- "$TMP_FILE"
    TMP_FILE=
  fi
  if [[ -n "$TMP_CONFIG" ]]; then
    rm -f -- "$TMP_CONFIG"
    TMP_CONFIG=
  fi
}

main () {
  local tool file status failed=0 pending=0
  parse_args "$@"
  for tool in curl sha256sum sha1sum realpath mktemp awk od tr; do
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
    if fetch "$file" "${FILES[$file]}"; then
      continue
    else
      status=$?
      cleanup
      if [[ "$status" == 2 ]]; then
        pending=$((pending + 1))
      else
        failed=$((failed + 1))
        [[ "$UPDATE_CHECKSUMS" == yes ]] || exit 1
      fi
    fi
  done
  echo "FTP repository update complete: $failed failed, $pending pending."
  [[ "$failed" == 0 && "$pending" == 0 ]]
}

main "$@"
