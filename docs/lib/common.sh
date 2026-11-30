#!/usr/bin/env bash
# Antigravity Linux Common Library (Single Source of Truth & Core Utilities)
# Defines product metadata, platform resolution, and shared helpers.
set -euo pipefail

# ==============================================================================
# 1. Platform Detection
# ==============================================================================
if [ "$(uname -s)" != "Linux" ]; then
  printf 'ERROR: %s\n' "This script is for Linux only." >&2
  exit 1
fi

case "$(uname -m)" in
  x86_64|amd64)  AG_PLATFORM="linux-x64"; DESKTOP_TOP="Antigravity-x64" ;;
  aarch64|arm64) AG_PLATFORM="linux-arm"; DESKTOP_TOP="Antigravity-arm64" ;;
  *)
    printf 'ERROR: %s\n' "Unsupported CPU architecture: $(uname -m). Google currently provides x64 and ARM64 Linux builds." >&2
    exit 1
    ;;
esac

# ==============================================================================
# 2. Product Registry (Single Source of Truth)
# ==============================================================================
PRODUCTS=(desktop ide)

product_meta() {
  local id="$1" key="$2"
  case "$id:$key" in
    desktop:label)         printf '%s\n' "Antigravity 2.0" ;;
    desktop:bin)           printf '%s\n' "antigravity" ;;
    desktop:root)          printf '%s\n' "/opt/antigravity" ;;
    desktop:archive)       printf '%s\n' "Antigravity.tar.gz" ;;
    desktop:top)           printf '%s\n' "$DESKTOP_TOP" ;;
    desktop:sub)           printf '%s\n' "$DESKTOP_TOP" ;;
    desktop:exec_arg)      printf '%s\n' "%U" ;;
    desktop:mime)          printf '%s\n' "" ;;
    desktop:markers)       printf '%s\n' "antigravity-2" ;;
    desktop:next_markers)  printf '%s\n' "antigravity-cli" ;;
    desktop:patterns)      printf '%s\n' "Antigravity\.tar\.gz" ;;

    ide:label)             printf '%s\n' "Antigravity IDE" ;;
    ide:bin)               printf '%s\n' "antigravity-ide" ;;
    ide:root)              printf '%s\n' "/opt/antigravity-ide" ;;
    ide:archive)           printf '%s\n' "Antigravity-IDE.tar.gz" ;;
    ide:top)               printf '%s\n' "Antigravity IDE" ;;
    ide:sub)               printf '%s\n' "Antigravity-IDE" ;;
    ide:exec_arg)          printf '%s\n' "%F" ;;
    ide:mime)              printf '%s\n' "inode/directory;text/plain;application/x-code-workspace;application/x-antigravity-workspace;x-scheme-handler/antigravity-ide;" ;;
    ide:markers)           printf '%s\n' "antigravity-ide" ;;
    ide:next_markers)      printf '%s\n' "antigravity-sdk" ;;
    ide:patterns)          printf '%s\n' "Antigravity%20IDE\.tar\.gz|Antigravity\+IDE\.tar\.gz|Antigravity IDE\.tar\.gz" ;;

    *) err "Unknown product metadata: $id:$key" ;;
  esac
}

# ==============================================================================
# 3. System Helpers
# ==============================================================================
log()  { printf '%s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
err()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || err "Required command not found: $1"; }

spin_run() {
  local msg="$1"; shift
  if [ ! -t 1 ]; then
    log "$msg"
    "$@"
    return
  fi
  "$@" &
  local pid=$! i=0 rc=0 frames='|/-\'
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r[%s] %s' "${frames:$((i % 4)):1}" "$msg"
    i=$((i + 1))
    sleep 0.15
  done
  wait "$pid" || rc=$?
  printf '\r[%s] %s\n' "$([ "$rc" -eq 0 ] && echo "ok" || echo "fail")" "$msg"
  return "$rc"
}

require_root_or_reexec() {
  if [ "$(id -u)" -eq 0 ]; then
    return 0
  fi
  local installer_url="${ANTIGRAVITY_LINUX_INSTALLER_URL:-}"
  if command -v sudo >/dev/null 2>&1 && [ -n "${BASH_SOURCE[1]:-}" ] && [ -r "${BASH_SOURCE[1]}" ] && [ "${BASH_SOURCE[1]}" != "bash" ] && [ "${BASH_SOURCE[1]}" != "sh" ]; then
    exec sudo -E env "ANTIGRAVITY_LINUX_INSTALLER_URL=$installer_url" bash "${BASH_SOURCE[1]}" "$@"
  fi
  err "This command needs root. Re-run with: sudo -E bash <script>"
}

# Only accept tarball URLs from Google's official Antigravity hosts.
is_official_url() {
  case "$1" in
    https://antigravity.google/*|https://*.antigravity.google/*|https://storage.googleapis.com/antigravity-public/*|https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/*) return 0 ;;
    *) return 1 ;;
  esac
}

safe_replace_dir() {
  local newdir="$1" target="$2" prev="${2}.previous"
  rm -rf "$prev"
  if [ -d "$target" ]; then
    mv "$target" "$prev"
  fi
  if ! mv "$newdir" "$target"; then
    if [ -d "$prev" ] && [ ! -d "$target" ]; then
      mv "$prev" "$target"
      warn "Swap failed; previous installation restored at $target"
    fi
    err "Failed to move staged installation into place at $target"
  fi
  rm -rf "$prev"
}

fix_chrome_sandbox() {
  local sandbox="$1"
  if [ -f "$sandbox" ]; then
    chown root:root "$sandbox"
    chmod 4755 "$sandbox"
  fi
}

refresh_desktop_caches() {
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q /usr/share/icons/hicolor >/dev/null 2>&1 || true
  fi
}

installed_version() {
  local file="$1"
  cat "$file" 2>/dev/null || true
}

# Download from Google's official hosts only; verify gzip integrity; record sha256.
fast_download() {
  local url="$1" dest="$2"
  if ! is_official_url "$url"; then
    err "Refusing to download from a non-official URL: $url"
  fi
  if command -v aria2c >/dev/null 2>&1; then
    local dir filename
    dir="$(dirname "$dest")"
    filename="$(basename "$dest")"
    aria2c --console-log-level=warn --summary-interval=0 \
      -x 16 -s 16 -j 16 -k 1M --file-allocation=none --allow-overwrite=true --check-certificate=true \
      -d "$dir" -o "$filename" "$url" \
      || err "aria2c download failed: $url"
  else
    local curl_flags="-fsSL"
    [ -t 2 ] && curl_flags="-fL --progress-bar"
    # shellcheck disable=SC2086
    curl $curl_flags --retry 3 -o "$dest" "$url" \
      || err "Download failed: $url"
  fi
  if [ ! -s "$dest" ]; then
    err "Downloaded file is empty: $url"
  fi
  # A corrupted or tampered .tar.gz must not reach extraction (runs as root).
  if [ "$(head -c 2 "$dest" | od -An -tx1 | tr -d ' \n')" != "1f8b" ]; then
    err "Downloaded file is not a valid gzip archive: $url"
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$dest" | awk '{print $1}' > "${dest}.sha256"
  fi
}

# ==============================================================================
# 4. Download Resolver
# ==============================================================================
DOWNLOAD_PAGE="https://antigravity.google/download"

resolve_download_page() {
  local tmpdir="$1"
  local html="$tmpdir/download.html"
  curl -fsSL --compressed --retry 3 -o "$html" "$DOWNLOAD_PAGE"
  printf '%s\n' "$html"
}

resolve_download() {
  local page_file="$1"
  local id="$2"
  local label markers next_markers patterns
  label="$(product_meta "$id" label)"
  markers="$(product_meta "$id" markers)"
  next_markers="$(product_meta "$id" next_markers)"
  patterns="$(product_meta "$id" patterns)"

  local result url
  result=$(AG_PATTERNS="$patterns" awk -v platform="$AG_PLATFORM" -v label="$label" \
      -v markers="$markers" -v next_markers="$next_markers" '
    { buf = buf $0 "\n" }
    END {
      gsub(/\\\//, "/", buf)
      gsub(/&amp;/, "\\&", buf)
      n = split(markers, m_arr, ",")
      k = split(next_markers, nm_arr, ",")
      p_n = split(ENVIRON["AG_PATTERNS"], p_arr, "|")
      sec_n = 0
      for (i = 1; i <= n; i++) {
        for (q = 1; q <= 2; q++) {
          qt = (q == 1 ? "\"" : "\x27")
          s = index(buf, "id=" qt m_arr[i] qt)
          if (s > 0) {
            rest = substr(buf, s)
            found_end = 0
            for (j = 1; j <= k; j++) {
              for (q2 = 1; q2 <= 2; q2++) {
                qt2 = (q2 == 1 ? "\"" : "\x27")
                e = index(rest, "id=" qt2 nm_arr[j] qt2)
                if (e > 0) {
                  sections[++sec_n] = substr(rest, 1, e - 1)
                  found_end = 1
                  break
                }
              }
              if (found_end) break
            }
            if (!found_end) sections[++sec_n] = rest
            break
          }
        }
        if (sec_n > 0) break
      }
      sections[++sec_n] = buf

      url = ""
      for (si = 1; si <= sec_n && url == ""; si++) {
        sec = sections[si]
        for (pi = 1; pi <= p_n && url == ""; pi++) {
          re = "https?://[^\"\x27[:space:]<>)]*/" platform "/" p_arr[pi]
          tmp = sec
          while (match(tmp, re)) {
            url = substr(tmp, RSTART, RLENGTH)
            tmp = substr(tmp, RSTART + RLENGTH)
          }
        }
      }
      if (url == "") {
        printf "Could not find official %s tarball for %s on official Google download page\n", label, platform > "/dev/stderr"
        exit 1
      }
      ver = "unknown"
      if (match(url, "/antigravity-hub/[^/]+/") || match(url, "/stable/[^/]+/") || match(url, "/[0-9]+\\.[0-9]+\\.[0-9]+(-[^/]+)?/")) {
        v = substr(url, RSTART + 1, RLENGTH - 2)
        sub(/^antigravity-hub\//, "", v)
        sub(/^stable\//, "", v)
        sub(/-.*/, "", v)
        ver = v
      }
      print ver, url
    }
  ' "$page_file")
  url="${result#* }"
  is_official_url "$url" || err "Refusing non-official $label download URL: $url"
  printf '%s\n' "$result"
}

show_status() {
  log "Antigravity Linux status"
  for id in "${PRODUCTS[@]}"; do
    local label bin root ver_file sha_file
    label="$(product_meta "$id" label)"
    bin="$(product_meta "$id" bin)"
    root="$(product_meta "$id" root)"
    ver_file="$root/.antigravity-linux-version"
    sha_file="$root/.antigravity-linux-sha256"
    if [ -x "/usr/local/bin/$bin" ]; then
      log "- $label: installed ($(installed_version "$ver_file"))"
      if [ -s "$sha_file" ]; then
        log "  Tarball sha256: $(cat "$sha_file")"
      fi
      log "  Command: /usr/local/bin/$bin"
    else
      log "- $label: not installed by this helper"
    fi
  done
  if [ -x /usr/local/bin/antigravity-linux ]; then
    log "- Update helper: installed"
  else
    log "- Update helper: not installed"
  fi
}

# Derive every path from the product registry so uninstall cannot drift.
uninstall_all() {
  local root bin
  for id in "${PRODUCTS[@]}"; do
    bin="$(product_meta "$id" bin)"
    root="$(product_meta "$id" root)"
    rm -rf "$root" "${root}.new" "${root}.previous"
    rm -f "/usr/local/bin/$bin" "/usr/share/applications/$bin.desktop" \
          "/usr/share/icons/hicolor/512x512/apps/$bin.png"
  done
  rm -f /usr/local/bin/antigravity-linux
  refresh_desktop_caches
  log "Removed helper-managed Antigravity files."
}

asar_extract_icon_png() {
  local asar="$1" out="$2"
  local header_size json_size meta size offset
  header_size=$(od -An -tu4 -j 4 -N 4 "$asar" | tr -d ' \n')
  json_size=$(od -An -tu4 -j 12 -N 4 "$asar" | tr -d ' \n')
  [ -n "$header_size" ] && [ -n "$json_size" ] || return 1
  meta=$(tail -c +17 "$asar" | head -c "$json_size" | grep -oE '"icon\.png":[[:space:]]*\{[^}]+\}' | head -n1 || true)
  size=$(printf '%s\n' "$meta" | sed -n 's/.*"size":[[:space:]]*\([0-9][0-9]*\).*/\1/p')
  offset=$(printf '%s\n' "$meta" | sed -n 's/.*"offset":[[:space:]]*"\([0-9][0-9]*\)".*/\1/p')
  [ -n "$size" ] && [ -n "$offset" ] || return 1
  tail -c +$((8 + header_size + offset + 1)) "$asar" | head -c "$size" > "$out"
}

install_app_icon() {
  local id="$1" install_dir="$2" dest="$3"
  if [ "$id" = "desktop" ] && [ -f "$install_dir/resources/app.asar" ]; then
    asar_extract_icon_png "$install_dir/resources/app.asar" "$dest" || warn "Could not extract desktop icon; continuing."
  elif [ "$id" = "ide" ] && [ -f "$install_dir/resources/app/resources/linux/code.png" ]; then
    install -m 0644 "$install_dir/resources/app/resources/linux/code.png" "$dest"
  fi
}
