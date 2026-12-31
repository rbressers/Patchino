#!/bin/sh
# Makes the list of app versions with a known security hole that Patchino downloads.
# Started every day by patchino-known-holes.timer. When something fails, yesterday's list stays.
set -eu
here=$(dirname "$(readlink -f "$0")")
list=$here/../public_html/known-holes.json
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

get() { curl -fsSL --retry 3 --max-time 1200 -o "$1" "$2"; }

get release.json https://api.github.com/repos/CVEProject/cvelistV5/releases/latest
reports=$(python3 -c 'import json; print(next(a["browser_download_url"] for a in json.load(open("release.json"))["assets"] if a["name"].endswith("_all_CVEs_at_midnight.zip.zip")))')
get all.zip "$reports"
unzip -q all.zip cves.zip
rm all.zip
get cask.json https://formulae.brew.sh/api/cask.json
get kev.json https://raw.githubusercontent.com/cisagov/kev-data/develop/known_exploited_vulnerabilities.json

# Fails when it finds too little, so a broken source doesn't empty the list.
# Two processes instead of one per core, because eight need more memory than the service may use.
python3 -B - "$here" cves.zip cask.json kev.json > known-holes.json <<'PYTHON'
import multiprocessing, sys
multiprocessing.cpu_count = lambda: 2
sys.path.insert(0, sys.argv[1])
import known_holes
known_holes.main(*sys.argv[2:])
PYTHON
cp known-holes.json "$list.new"
mv "$list.new" "$list"
