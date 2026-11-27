#!/bin/sh
# Refreshes the IEEE registry CSVs (MA-L, MA-M, MA-S) used by the OUIRegistryPlugin.
# Usage: Scripts/update-registry.sh
# The next build regenerates the binary registry resource automatically.
set -eu

cd "$(dirname "$0")/../Registry"

# standards-oui.ieee.org answers 418 to bare/unknown user agents.
UA="Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
BASE="https://standards-oui.ieee.org"

fetch() {
    name="$1"; url="$2"
    tmp="$name.download"
    echo "Downloading $url"
    curl --fail --silent --show-error --location --retry 3 \
         -A "$UA" -H "Accept: text/csv,*/*" -o "$tmp" "$url"
    # Sanity check: header row must start with "Registry,Assignment".
    if ! head -c 64 "$tmp" | grep -q '^Registry,Assignment'; then
        echo "error: $url did not return the expected CSV" >&2
        rm -f "$tmp"; exit 1
    fi
    mv "$tmp" "$name"
    echo "  $(($(wc -l < "$name") - 1)) entries -> Registry/$name"
}

fetch oui.csv   "$BASE/oui/oui.csv"
fetch mam.csv   "$BASE/oui28/mam.csv"
fetch oui36.csv "$BASE/oui36/oui36.csv"
