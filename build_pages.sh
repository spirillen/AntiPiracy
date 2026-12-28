#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${PAGES_OUTPUT_DIR:-${ROOT_DIR}/public}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

for cmd in curl gzip sort python3; do
  command -v "$cmd" >/dev/null || {
    printf 'Required command not found: %s\n' "$cmd" >&2
    exit 1
  }
done

fetch_gzip() {
  local url="$1" output="$2" archive="${TMP_DIR}/download.gz"
  curl --fail --location --silent --show-error --retry 3 "$url" -o "$archive"
  gzip -t "$archive"
  gzip -dc "$archive" > "$output"
  test -s "$output"
}

fetch_text() {
  local url="$1" output="$2"
  curl --fail --location --silent --show-error --retry 3 "$url" -o "$output"
  test -s "$output"
}

mkdir -p "${TMP_DIR}/stage"
: > "${TMP_DIR}/p2p.raw"
: > "${TMP_DIR}/cidr.raw"

for id in ydxerpxkpcfqjaybcssw gyisgnzbhppbvsphucsw uwnukjqktoggdknzrhgh; do
  fetch_gzip \
    "https://list.iblocklist.com/?list=${id}&fileformat=p2p&archiveformat=gz" \
    "${TMP_DIR}/p2p-${id}"
  cat "${TMP_DIR}/p2p-${id}" >> "${TMP_DIR}/p2p.raw"

  fetch_gzip \
    "https://list.iblocklist.com/?list=${id}&fileformat=cidr&archiveformat=gz" \
    "${TMP_DIR}/cidr-${id}"
  cat "${TMP_DIR}/cidr-${id}" >> "${TMP_DIR}/cidr.raw"
done

fetch_gzip 'https://silo.glasz.org/antip2p.list.gz' "${TMP_DIR}/antip2p"
cat "${TMP_DIR}/antip2p" >> "${TMP_DIR}/p2p.raw"
sed -E '/192\.168\.0\.0-192\.168\.255\.255|RFC5735|FNLC|RFC1918/d' \
  "${TMP_DIR}/antip2p" | cut -d ':' -f 2 >> "${TMP_DIR}/cidr.raw"

for name in extra spy update; do
  fetch_text \
    "https://raw.githubusercontent.com/crazy-max/WindowsSpyBlocker/master/data/p2p/${name}.txt" \
    "${TMP_DIR}/windows-${name}"
  sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' \
    "${TMP_DIR}/windows-${name}" >> "${TMP_DIR}/p2p.raw"
done

sed -E \
  '/192\.168\.0\.0-192\.168\.255\.255|RFC5735|FNLC|RFC1918|0\.0\.0\.0|0000:0000:0000:0000:0000:0000:0000:0000/d' \
  "${TMP_DIR}/p2p.raw" |
  LC_ALL=C sort -u > "${TMP_DIR}/stage/torrent.p2p"

python3 - "${TMP_DIR}/cidr.raw" "${TMP_DIR}/stage/torrent.cidr" <<'PY'
import ipaddress
import sys

source, destination = sys.argv[1:]
networks = set()
bad_lines = []

with open(source, encoding="utf-8") as file:
    for number, raw in enumerate(file, 1):
        value = raw.strip()
        if not value or value.startswith("#"):
            continue
        try:
            if "-" in value:
                first, last = (part.strip() for part in value.split("-", 1))
                start = ipaddress.ip_address(first)
                end = ipaddress.ip_address(last)
                if start.version != end.version or int(start) > int(end):
                    raise ValueError("invalid address range")
                networks.update(ipaddress.summarize_address_range(start, end))
            else:
                networks.add(ipaddress.ip_network(value, strict=False))
        except ValueError:
            bad_lines.append((number, value))

if bad_lines:
    sample = "\n".join(f"line {n}: {value}" for n, value in bad_lines[:5])
    sys.exit(f"Unrecognized CIDR input; refusing to publish:\n{sample}")

ordered = sorted(
    networks,
    key=lambda net: (net.version, int(net.network_address), net.prefixlen),
)
with open(destination, "w", encoding="utf-8", newline="\n") as file:
    for network in ordered:
        file.write(f"{network}\n")
PY

gzip -n -9 -c "${TMP_DIR}/stage/torrent.p2p" \
  > "${TMP_DIR}/stage/torrent.p2p.gz"

for file in torrent.p2p torrent.p2p.gz torrent.cidr; do
  test -s "${TMP_DIR}/stage/${file}" || {
    printf 'Build produced an empty file: %s\n' "$file" >&2
    exit 1
  }
done

mkdir -p "$OUT_DIR"
install -m 0644 "${TMP_DIR}/stage/"* "$OUT_DIR/"
printf 'Built Pages files in %s:\n' "$OUT_DIR"
du -h "${OUT_DIR}/torrent.p2p" "${OUT_DIR}/torrent.p2p.gz" "${OUT_DIR}/torrent.cidr"
