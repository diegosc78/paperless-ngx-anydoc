#!/usr/bin/env bash
# Lint for THIS repository (the overlay), not for upstream code. Run: make lint
# Fast and offline; exits non-zero on the first category of problems found.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

fail=0 # overall result
sec=0  # did the current check fail? `ok` only reports success when it did not
bad() { printf 'FAIL  %b\n' "$*" >&2; fail=1; sec=1; }
ok() { [ "$sec" = 0 ] && printf 'ok    %s\n' "$*"; sec=0; return 0; }
files() { git ls-files -co --exclude-standard 2>/dev/null || find . -type f -not -path './build/*' -not -path './.venv-build/*' -not -path './.git/*'; }

# 1. Shell scripts: syntax (+ shellcheck when available)
for s in scripts/*.sh; do bash -n "$s" || bad "bash syntax error in $s"; done
if command -v shellcheck >/dev/null; then
  shellcheck -x scripts/*.sh && ok "shellcheck" || bad "shellcheck findings"
else
  echo "skip  shellcheck (not installed)"
fi
ok "shell syntax"

# 2. No secrets in versioned files (the original fork leaked a real SECRET_KEY this way)
secrets="$(files | xargs -r grep -nE '^[[:space:]]*PAPERLESS_SECRET_KEY=' 2>/dev/null |
  grep -vE 'PAPERLESS_SECRET_KEY=(change-me|\$\{|<)?[[:space:]]*(#.*)?$' || true)"
[ -z "$secrets" ] || bad "real-looking PAPERLESS_SECRET_KEY committed:\n$secrets"
files | xargs -r grep -lE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' 2>/dev/null | grep . && bad "private key in repo" || true
files | grep '^deploy/' | xargs -r grep -nE '[A-Za-z0-9_-]{64,}' && bad "long token-like string in deploy/" || true
ok "no secrets"

# 3. Upstream version marker
grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+$' UPSTREAM_VERSION || bad "UPSTREAM_VERSION must contain a tag like v3.6.0"
ok "UPSTREAM_VERSION=$(cat UPSTREAM_VERSION)"

# 4. Patches keep full blob hashes (needed for `git apply --3way`) and match their file name
for p in overlay/patches/*.patch; do
  [ -e "$p" ] || continue
  [[ "$(head -1 "$p")" == "diff --git "* ]] || bad "$p: not a git diff" # no `| grep -q`: SIGPIPE + pipefail
  grep -qE '^index [0-9a-f]{40}\.\.[0-9a-f]{40}' "$p" || bad "$p: missing full-index line (regenerate with make save)"
  target="$(grep -m1 '^+++ b/' "$p" | sed 's#^+++ b/##')"
  [ -z "$target" ] || [ "$(sed 's#/#__#g' <<<"$target").patch" = "$(basename "$p")" ] || bad "$p: name does not match target $target"
  [ ! -e "overlay/files/$target" ] || bad "$target is both a patch and a verbatim file"
done
ok "patches"

# 5. deps.txt: bounded ranges only
while IFS= read -r d; do
  grep -qE '^[A-Za-z0-9_.-]+(>=|~=|==).*(,<|~=|==)' <<<"$d" || bad "unbounded dependency in overlay/deps.txt: $d"
done < <(grep -vE '^[[:space:]]*(#|$)' overlay/deps.txt)
ok "deps bounded"

# 6. Personal compose file is valid
if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  tmp="$(mktemp -d)"
  cp deploy/docker-compose.yml deploy/.env "$tmp/"
  cp deploy/docker-compose.env.example "$tmp/docker-compose.env"
  (cd "$tmp" && docker compose config -q) && ok "docker compose config" || bad "deploy/docker-compose.yml is invalid"
  rm -rf "$tmp"
else
  echo "skip  docker compose config (docker not available)"
fi

# 7. Documentation lists every make target
for t in $(grep -hoE '^[a-z-]+:' Makefile | tr -d ':' | grep -vx help); do
  grep -q "make $t" FORK.md || bad "FORK.md does not mention 'make $t'"
done
ok "FORK.md covers the Makefile targets"

exit "$fail"
