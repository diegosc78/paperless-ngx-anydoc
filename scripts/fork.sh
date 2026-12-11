#!/usr/bin/env bash
# Single entry point for every automated step of the fork workflow (see FORK.md).
# Normally run through `make <target>`; `scripts/fork.sh help` lists the commands.
#
# Model: this repo holds only our delta ("overlay"). `build/` is a disposable
# checkout of an upstream paperless-ngx release tag with the overlay applied.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${BUILD_DIR:-$ROOT/build}"
OVERLAY="$ROOT/overlay"
UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/paperless-ngx/paperless-ngx.git}"
IMAGE="${IMAGE:-docker.io/ponte124/paperless-ngx}"
SEMVER_RE='^v[0-9]+\.[0-9]+\.[0-9]+$'
# Files that are generated from overlay/deps.txt and therefore never saved as patches.
GENERATED=(pyproject.toml uv.lock)
# Quick test selection for `verify` (FULL=1 runs upstream's complete default suite).
QUICK_TESTS=(
  src/paperless/tests/parsers/anydoc
  src/paperless/tests/test_registry.py
  src/paperless/tests/test_parser_utils.py
  src/paperless/tests/parsers/test_text_parser.py
  src/paperless/tests/parsers/test_tika_parser.py
  src/paperless/tests/parsers/test_remote_parser.py
)
NO_SERVICES='not live and not nginx and not gotenberg and not tika and not greenmail'

export UV_PROJECT_ENVIRONMENT="${UV_PROJECT_ENVIRONMENT:-$ROOT/.venv-build}"
unset VIRTUAL_ENV # an activated venv of another project only produces uv warnings

info() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
bgit() { git -C "$BUILD" "$@"; }
deps() { grep -vE '^[[:space:]]*(#|$)' "$OVERLAY/deps.txt" 2>/dev/null || true; }
base_version() { [ -f "$ROOT/UPSTREAM_VERSION" ] && tr -d '[:space:]' <"$ROOT/UPSTREAM_VERSION" || true; }
need_build() { [ -d "$BUILD/.git" ] || die "build/ does not exist yet. Run: make apply"; }
build_version() { bgit describe --tags --exact-match HEAD 2>/dev/null || die "build/ is not at an upstream tag. Run: make apply"; }

latest_version() {
  git ls-remote --tags --refs "$UPSTREAM_URL" 'v*' |
    awk '{sub("refs/tags/", "", $2); print $2}' | grep -E "$SEMVER_RE" | sort -V | tail -1
}

# "latest" / empty -> newest stable upstream tag; otherwise validate vX.Y.Z.
resolve_version() {
  local v="${1:-latest}"
  [ "$v" = latest ] && v="$(latest_version)"
  [[ "$v" =~ $SEMVER_RE ]] || die "'$v' is not a release tag like v3.6.0"
  echo "$v"
}

# Python the upstream image runs (e.g. python3.14 in the Dockerfile) so tests match production.
python_version() { grep -oE 'python3\.[0-9]+' "$BUILD/Dockerfile" | head -1 | sed 's/^python//'; }

# Always run the exact uv that upstream's Dockerfile pins. An older local uv rewrites
# uv.lock in an older format revision and re-marks hundreds of unrelated lines.
uv_version() { grep -oE 'astral-sh/uv:[0-9]+\.[0-9]+\.[0-9]+' "$BUILD/Dockerfile" | head -1 | sed 's#.*:##'; }
uvp() { uvx --quiet --from "uv==$(uv_version)" uv "$@"; }

# Fingerprint of build/'s working tree. `apply`/`fetch` wipe build/, so they refuse to run when
# it differs from the fingerprint recorded after the last apply/save (= unsaved manual edits).
STAMP="$BUILD/.git/fork-state"
state_hash() {
  (cd "$BUILD" && { git status --porcelain -uall; git ls-files -mo --exclude-standard | sort | xargs -r sha256sum; } | sha256sum | cut -d' ' -f1)
}
record_state() { state_hash >"$STAMP"; }
guard_unsaved() {
  [ "${FORCE:-0}" = 1 ] && return 0
  [ -f "$STAMP" ] || return 0
  [ "$(state_hash)" = "$(cat "$STAMP")" ] ||
    die "build/ has edits that are not in overlay/ yet; applying would DELETE them. Run 'make save' to keep them (or FORCE=1 to discard)."
}

# ---------------------------------------------------------------- status / outdated
cmd_status() {
  local base latest
  base="$(base_version)"
  latest="$(latest_version)"
  echo "overlay validated against : ${base:-<none>}"
  echo "latest upstream release   : $latest"
  if [ "$base" = "$latest" ]; then
    echo "Up to date."
  else
    echo "NEW upstream release -> run: make upgrade"
    echo "Release notes: https://github.com/paperless-ngx/paperless-ngx/releases/tag/$latest"
    [ "${1:-}" = "--strict" ] && exit 10
  fi
  return 0
}

cmd_outdated() {
  info "Python dependencies of the fork (overlay/deps.txt)"
  local line name spec latest locked
  while IFS= read -r line; do
    name="$(sed -E 's/[<>=!~ ].*//' <<<"$line")"
    spec="${line#"$name"}"
    latest="$(curl -fsS --max-time 20 "https://pypi.org/pypi/$name/json" | jq -r .info.version || echo '?')"
    locked="-"
    [ -f "$BUILD/uv.lock" ] && locked="$(awk -v n="$name" '$0=="name = \""n"\""{f=1;next} f&&/^version/{gsub(/"/,"",$3);print $3;exit}' "$BUILD/uv.lock")"
    printf '  %-20s spec=%-16s locked=%-9s latest-on-pypi=%s\n' "$name" "$spec" "${locked:-?}" "$latest"
  done < <(deps)
  info "Container images in deploy/docker-compose.yml (pinned tags only: newest within the same major)"
  local img repo tag ns nm major newest overall
  while IFS= read -r img; do
    [[ "$img" == *'${'* ]] && continue # our own image (PAPERLESS_TAG)
    repo="${img%%:*}"
    tag="${img##*:}"
    repo="${repo#docker.io/}"
    [[ "$repo" == */* ]] || repo="library/$repo"
    ns="${repo%%/*}"
    nm="${repo#*/}"
    if [[ "$tag" =~ ^[0-9]+(-.*)?$ ]]; then # e.g. 12 or 9-alpine: floating on purpose, follows by itself
      printf '  %-28s current=%-10s floating tag (nothing to bump)\n' "$ns/$nm" "$tag"
      continue
    fi
    major="${tag%%.*}"
    newest="$(curl -fsS --max-time 20 "https://hub.docker.com/v2/repositories/$ns/$nm/tags?page_size=100&name=$major." |
      jq -r '.results[].name' | grep -E "^${major}(\.[0-9]+){1,2}\$" | sort -V | tail -1 || true)"
    overall="$(curl -fsS --max-time 20 "https://hub.docker.com/v2/repositories/$ns/$nm/tags?page_size=100&ordering=last_updated" |
      jq -r '.results[].name' | grep -E '^[0-9]+\.[0-9]+(\.[0-9]+)?$' | sort -V | tail -1 || true)"
    printf '  %-28s current=%-8s newest-in-major-%s=%-9s newest-overall=%s\n' "$ns/$nm" "$tag" "$major" "${newest:-?}" "${overall:-?}"
  done < <(grep -E '^\s+image:' "$ROOT/deploy/docker-compose.yml" | awk '{print $2}')
  echo "  NOTE: a newer MAJOR is not a plain bump. Test it first: make live GOTENBERG_IMAGE=<image:tag> (FORK.md section 8)."
}

# ---------------------------------------------------------------- fetch / apply
cmd_fetch() {
  local v base t
  v="$(resolve_version "${1:-}")"
  base="$(base_version)"
  [ -d "$BUILD/.git" ] && guard_unsaved
  if [ ! -d "$BUILD/.git" ] || [ "$(bgit remote get-url origin 2>/dev/null)" != "$UPSTREAM_URL" ]; then
    rm -rf "$BUILD"
    mkdir -p "$BUILD"
    git -C "$BUILD" init -q
    bgit remote add origin "$UPSTREAM_URL"
  fi
  # The previous version is needed too: `git apply --3way` merges against its blobs.
  for t in "$v" "$base"; do
    [ -n "$t" ] || continue
    bgit rev-parse -q --verify "refs/tags/$t" >/dev/null 2>&1 && continue
    info "fetching upstream $t (shallow)"
    bgit fetch -q --depth 1 --no-tags origin "refs/tags/$t:refs/tags/$t"
  done
  bgit checkout -q --force --detach "$v"
  bgit clean -fdq
}

cmd_apply() {
  local v f p failed=() out n
  v="$(resolve_version "${1:-}")"
  cmd_fetch "$v"
  bgit reset -q --hard "$v"
  bgit clean -fdq
  info "overlay -> build/ on upstream $v"

  if [ -d "$OVERLAY/files" ]; then
    while IFS= read -r f; do
      f="${f#./}"
      if bgit cat-file -e "$v:$f" 2>/dev/null; then
        die "overlay/files/$f now EXISTS upstream in $v. Compare both; then delete the overlay copy or convert it into a patch (FORK.md section 4)."
      fi
    done < <(cd "$OVERLAY/files" && find . -type f ! -name '*.pyc' ! -path '*/__pycache__/*')
    cp -a "$OVERLAY/files/." "$BUILD/"
    echo "  files   : $(cd "$OVERLAY/files" && find . -type f ! -name '*.pyc' ! -path '*/__pycache__/*' | wc -l) copied"
  fi

  for p in "$OVERLAY"/patches/*.patch; do
    [ -e "$p" ] || continue
    if out="$(bgit apply --3way --whitespace=nowarn "$p" 2>&1)"; then
      echo "  patch   : ok   $(basename "$p")"
    else
      echo "  patch   : FAIL $(basename "$p")"
      sed 's/^/              git: /' <<<"$out" | head -4
      failed+=("$p")
    fi
  done

  if [ -n "$(deps)" ]; then
    info "adding fork dependencies (uv add, refreshes uv.lock)"
    mapfile -t _deps < <(deps)
    (cd "$BUILD" && uvp add --no-sync --quiet "${_deps[@]}")
    printf '  dep     : %s\n' "${_deps[@]}"
  fi
  record_state # baseline for guard_unsaved (also when patches failed: the user's fixes will differ from it)

  if ((${#failed[@]})); then
    cat >&2 <<EOF

PATCHES THAT DID NOT APPLY CLEANLY: ${#failed[@]}
EOF
    for p in "${failed[@]}"; do
      f="$(grep -m1 '^+++ b/' "$p" | sed 's#^+++ b/##')"
      n="$(grep -c '^<<<<<<<' "$BUILD/$f" 2>/dev/null || true)"
      printf '  - %s\n      target file : build/%s\n' "$(basename "$p")" "$f" >&2
      if [ "${n:-0}" -gt 0 ]; then
        printf '      state       : %s conflict marker(s) to resolve\n' "$n" >&2
      else
        printf '      state       : NOT applied (no markers): redo the change by hand, guided by the patch\n' >&2
      fi
    done
    cat >&2 <<EOF

What to do (FORK.md section 4):
  1. Open each target file in build/ and resolve the <<<<<<< markers, or re-do
     the intended change by hand if the patch was not applied at all.
     The intent of each patch is in the patch file itself (overlay/patches/).
  2. make verify      (checks the result)
  3. make save        (regenerates overlay/ from your fixed build/ and records the version)
EOF
    exit 2
  fi
  echo "  result  : all patches applied"
}

# ---------------------------------------------------------------- report
# Functional diff (comments/blank lines stripped) of our deploy files against upstream's: what is
# left are our intentional differences plus anything upstream changed that we may want to copy.
deploy_diff() {
  local v="$1" pair up ours
  for pair in "docker-compose.mariadb.yml:docker-compose.yml" "docker-compose.env:docker-compose.env.example"; do
    up="${pair%%:*}"
    ours="${pair##*:}"
    info "deploy/$ours  vs  upstream docker/compose/$up @ $v   ('<' upstream, '>' ours)"
    diff <(bgit show "$v:docker/compose/$up" | grep -vE '^[[:space:]]*(#|$)') \
      <(grep -vE '^[[:space:]]*(#|$)' "$ROOT/deploy/$ours") || true
  done
}

cmd_report() {
  local v base
  v="$(resolve_version "${1:-$(build_version)}")"
  base="$(base_version)"
  deploy_diff "$v"
  if [ -z "$base" ] || [ "$base" = "$v" ]; then
    echo "(no previous version to compare against)"
    return 0
  fi
  info "Upstream changes $base -> $v in areas the fork depends on (overlay/watch.txt)"
  mapfile -t _paths < <(grep -vE '^[[:space:]]*(#|$)' "$OVERLAY/watch.txt")
  bgit diff --stat "$base" "$v" -- "${_paths[@]}" || true
  echo
  echo "Full diff of one file : git -C build diff $base $v -- <path>"
  echo "Release notes         : https://github.com/paperless-ngx/paperless-ngx/releases/tag/$v"
}

# ---------------------------------------------------------------- verify
changed_py_files() {
  local f
  while IFS= read -r f; do
    [ -f "$BUILD/$f" ] && echo "$f"
  done < <(bgit status --porcelain -uall | sed -E 's/^.{3}//; s/.* -> //' | grep -E '\.py$' || true)
}

cmd_verify() {
  need_build
  local py files
  py="$(python_version)"
  info "uv.lock consistent with pyproject.toml"
  (cd "$BUILD" && uvp lock --check)

  info "python environment (python $py; first run downloads dependencies)"
  (cd "$BUILD" && uvp sync --frozen --python "$py" --group testing --group lint --quiet)

  info "ruff on changed/new python files (read-only: --no-fix)"
  mapfile -t files < <(changed_py_files)
  if ((${#files[@]})); then
    (cd "$BUILD" && uvp run --frozen ruff check --no-fix "${files[@]}" && uvp run --frozen ruff format --check "${files[@]}")
  fi

  if [ "${FULL:-0}" = 1 ]; then
    info "FULL test suite (upstream default pytest configuration; slow)"
    (cd "$BUILD" && uvp run --frozen pytest)
  else
    info "quick tests (fork + the upstream areas it hooks into). FULL=1 for everything"
    (cd "$BUILD" && uvp run --frozen pytest -o addopts="" -q -m "$NO_SERVICES" "${QUICK_TESTS[@]}")
  fi
  info "verify: OK"
}

# ---------------------------------------------------------------- save
cmd_save() {
  need_build
  local v f name n_new=0 n_patch=0
  v="$(build_version)"
  bgit add -A
  # NOT `| grep -q`: with pipefail the early exit of grep -q SIGPIPEs git and the check silently passes.
  if [ -n "$(bgit diff --cached -U0 HEAD | grep -E '^\+(<<<<<<<|>>>>>>>)' || true)" ]; then
    bgit reset -q
    die "conflict markers (<<<<<<< / >>>>>>>) still present in build/. Resolve them first."
  fi
  rm -rf "$OVERLAY/files" "$OVERLAY/patches"
  mkdir -p "$OVERLAY/files" "$OVERLAY/patches"
  while IFS= read -r f; do
    [[ " ${GENERATED[*]} " == *" $f "* ]] && continue
    mkdir -p "$OVERLAY/files/$(dirname "$f")"
    cp -a "$BUILD/$f" "$OVERLAY/files/$f"
    n_new=$((n_new + 1))
  done < <(bgit diff --cached --name-only --no-renames --diff-filter=A HEAD)
  while IFS= read -r f; do
    [[ " ${GENERATED[*]} " == *" $f "* ]] && continue
    name="$(sed 's#/#__#g' <<<"$f")"
    bgit diff --cached --full-index --no-renames HEAD -- "$f" >"$OVERLAY/patches/$name.patch"
    n_patch=$((n_patch + 1))
  done < <(bgit diff --cached --name-only --no-renames --diff-filter=MDT HEAD)
  bgit reset -q
  record_state
  echo "$v" >"$ROOT/UPSTREAM_VERSION"
  info "saved: $n_new new file(s) -> overlay/files, $n_patch patch(es) -> overlay/patches, UPSTREAM_VERSION=$v"
  echo "Review with: git status && git diff   (then commit)"
}

# ---------------------------------------------------------------- upgrade (one shot)
cmd_upgrade() {
  local v
  v="$(resolve_version "${1:-}")"
  cmd_apply "$v"
  cmd_report "$v"
  cmd_verify
  cmd_save
  cat <<EOF

Upgrade to $v finished. Next steps (FORK.md, 'Paso a paso'):
  make image smoke      # build the container and smoke-test it
  git add -A && git commit -m "Upgrade to upstream $v"
EOF
}

# ---------------------------------------------------------------- image / smoke
image_tag() { echo "${TAG:-$(date +%y.%-m.%-d)}"; }

cmd_image() {
  need_build
  local v tag
  v="$(build_version)"
  tag="$(image_tag)"
  info "docker buildx build --load $IMAGE:$tag (upstream $v + overlay)"
  # --pull refreshes floating base tags; NOCACHE=1 also re-runs apt so OS security fixes are
  # picked up (use it for the image you deploy; cached rebuilds can keep stale packages).
  docker buildx build --load --pull ${NOCACHE:+--no-cache} \
    --label "fork.upstream.version=$v" \
    --label "fork.overlay.revision=$(git -C "$ROOT" rev-parse --verify -q --short HEAD || echo uncommitted)" \
    -t "$IMAGE:$tag" "$BUILD"
  echo
  echo "Built $IMAGE:$tag"
  echo "Update PAPERLESS_TAG in deploy/.env, then: make smoke ; docker push $IMAGE:$tag"
}

cmd_smoke() {
  local tag
  tag="$(image_tag)"
  info "smoke test inside $IMAGE:$tag"
  docker run --rm --entrypoint python3 \
    -v "$ROOT/scripts/smoke_in_container.py:/smoke.py:ro" \
    -v "$BUILD/src/paperless/tests/samples:/samples:ro" \
    -v "$BUILD/src/paperless_testing/sample_files:/sample_files:ro" \
    -w /usr/src/paperless/src \
    -e PYTHONPATH=/usr/src/paperless/src \
    -e PAPERLESS_SECRET_KEY=smoke -e PAPERLESS_DATA_DIR=/tmp/smoke-data \
    "$IMAGE:$tag" /smoke.py
}

# Runs the tests that need a real Gotenberg (office -> PDF rendition) against the very image
# pinned in deploy/docker-compose.yml (or GOTENBERG_IMAGE=...), so a Gotenberg bump is validated
# before it is deployed. Gotenberg 9 fails today: it renamed the 'pdfa' form field that
# gotenberg-client (and upstream's own Tika parser) still send. See FORK.md section 8.
cmd_live() {
  need_build
  local img name port i
  img="${GOTENBERG_IMAGE:-$(grep -E '^\s+image: .*gotenberg' "$ROOT/deploy/docker-compose.yml" | awk '{print $2}' | head -1)}"
  [ -n "$img" ] || die "no gotenberg image found in deploy/docker-compose.yml"
  name="fork-live-gotenberg-$$"
  info "starting $img"
  docker run -d --rm --name "$name" -p 127.0.0.1::3000 "$img" gotenberg \
    --chromium-disable-javascript=true "--chromium-allow-list=file:///tmp/.*" >/dev/null
  # shellcheck disable=SC2064
  trap "docker rm -f '$name' >/dev/null 2>&1 || true" EXIT
  port="$(docker port "$name" 3000/tcp | head -1 | sed 's/.*://')"
  for i in $(seq 1 60); do
    curl -fsS "http://127.0.0.1:$port/health" >/dev/null 2>&1 && break
    [ "$i" = 60 ] && die "gotenberg did not become healthy"
    sleep 1
  done
  info "live tests (marker: gotenberg) against 127.0.0.1:$port"
  (cd "$BUILD" && PAPERLESS_CI_TEST=1 PAPERLESS_ANYDOC_GOTENBERG_ENDPOINT="http://127.0.0.1:$port" \
    uvp run --frozen pytest -o addopts="" -q -m gotenberg src/paperless/tests/parsers/anydoc)
}

cmd_help() {
  cat <<'EOF'
fork.sh commands (normally via make):
  status [--strict]   compare UPSTREAM_VERSION with the newest upstream release
  outdated            newest PyPI / Docker Hub versions of what the fork pins
  fetch [vX.Y.Z]      shallow-fetch upstream tag into build/
  apply [vX.Y.Z]      fetch + apply overlay (files, patches, deps) on a pristine tree
  report [vX.Y.Z]     upstream changes since UPSTREAM_VERSION in watched paths
  verify              lock check + ruff + tests (FULL=1 for the whole suite)
  save                regenerate overlay/ from the current build/ and record version
  upgrade [vX.Y.Z]    apply + report + verify + save (default: latest)
  image               docker build (TAG=... to override the date tag)
  smoke               run the built image and parse real samples with the fork parser
  live                run the Gotenberg-backed tests against the Gotenberg image in deploy/
  clean               delete build/ and the build virtualenv
EOF
}

case "${1:-help}" in
  status) shift; cmd_status "$@" ;;
  outdated) cmd_outdated ;;
  fetch) shift; cmd_fetch "$@" ;;
  apply) shift; cmd_apply "$@" ;;
  report) shift; cmd_report "$@" ;;
  verify) cmd_verify ;;
  save) cmd_save ;;
  upgrade) shift; cmd_upgrade "$@" ;;
  image) cmd_image ;;
  smoke) cmd_smoke ;;
  live) cmd_live ;;
  clean) rm -rf "$BUILD" "$ROOT/.venv-build" ;;
  help | -h | --help) cmd_help ;;
  *) cmd_help; exit 1 ;;
esac
