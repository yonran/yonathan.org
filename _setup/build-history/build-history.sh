#!/usr/bin/env bash
set -euo pipefail
export GIT_PAGER=cat
export PAGER=cat

# Incrementally builds the `built-site` branch: one commit per master commit
# whose rendered _site/build output actually changed, using the era-correct
# cobalt binary for each commit. Safe to re-run - commits already recorded
# in $PROCESSED are skipped without rebuilding. Pass --full to wipe and
# rebuild from scratch (e.g. after fixing a bug in this script itself).
#
# Version policy: stay on the oldest cobalt version that still works. Start
# at the oldest available version and carry it forward commit to commit;
# only escalate to the next available version when the current one actually
# fails to build, or at a commit with real evidence of an explicit upgrade
# (EXPLICIT_BUMPS below - only two exist: 876fd81 "Upgrade to cobalt
# 0.12.2", and 91b7f49, this session's own real _cobalt.yml rewrite for
# 0.18.0). Every other version change in this repo's real history is
# unverifiable - there's no evidence any rebuild happened at all between
# 2018 and today - so we don't guess at intermediate versions.
#
# Requires a compiled cobalt binary per version under $VBASE/<version>/bin/cobalt.
# These are NOT checked into git (large Rust build artifacts) - rebuild with:
#   cargo install cobalt-bin@<version> --root "$VBASE/<version>" --force
# Some older versions need extra help compiling on modern toolchains/macOS:
#   - onig_sys (syntect's oniguruma binding) needs cmake: run under
#     `nix-shell -p cmake` (or otherwise get cmake on PATH), and modern cmake
#     refuses ancient CMakeLists.txt without
#     CMAKE_POLICY_VERSION_MINIMUM=3.5 set in the environment.
#   - cobalt 0.12.2's dependency tree (via syntect 1.8.0) needs 3 patches to
#     compile on a modern rustc:
#       1. crates.io yanked the entire xml-rs 0.x line below 0.8.4 (plist
#          0.2.x hard-pins xml-rs=0.4.1, exactly yanked). A fresh
#          `cargo install` can't resolve this - yanked versions are excluded
#          from new resolution even though the .crate file is still
#          downloadable. Fix: build from the actual cobalt.rs GitHub repo's
#          v0.12.2 tag instead, which has a committed Cargo.lock already
#          pinning xml-rs=0.4.1 - `cargo build --locked` honors an
#          already-resolved yanked version, it just can't choose one fresh.
#       2. traitobject 0.1.0 fails to compile on any modern-ish rustc
#          (E0119, conflicting trait-object impls - a compiler strictness
#          change). Fix: `cargo update -p traitobject --precise 0.1.1`.
#       3. url 1.7.0 fails on rustc's stricter borrow checker (E0713). Fix:
#          `cargo update -p url --precise 1.7.2`.
#       4. liquid 0.14.3 (cobalt's own template engine) hits a type-inference
#          ambiguity (E0283) from newer stdlib `impl AsRef<T> for String`
#          additions - no newer 0.14.x release fixes it. Fix: vendor a local
#          copy with the compiler-suggested turbofish type annotations added
#          to the two ambiguous `Index::with_key(x.as_ref())` call sites in
#          src/compiler/parser.rs, and add a `[patch.crates-io]` in
#          Cargo.toml pointing `liquid` at that local path.

CACHE="${BUILD_HISTORY_CACHE:-$HOME/.cache/yonathan-org-build-history}"
CLONE="$CACHE/build-history-clone"
VBASE="$CACHE/cobalt-versions"
WORKDIR="$CACHE/build-work"
FIXED_TEMPLATES="$CACHE/fixed-templates"
STAGE="$CACHE/built-site-stage"
PROCESSED="$CACHE/processed.txt"
VERSION_LOG="$CACHE/version-log.txt"
MIGRATE_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/migrate_frontmatter.py"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

FULL=0
if [ "${1:-}" == "--full" ]; then
  FULL=1
fi

mkdir -p "$FIXED_TEMPLATES" "$WORKDIR" "$STAGE"
if [ ! -d "$CLONE" ]; then
  git clone -q "$REPO" "$CLONE"
fi
git -C "$CLONE" fetch -q origin 2>/dev/null || true
git -C "$CLONE" show 876fd81d301227bf7d35cfe952cbf73a889492e3:_layouts/default.liquid > "$FIXED_TEMPLATES/default.liquid"
git -C "$CLONE" show 876fd81d301227bf7d35cfe952cbf73a889492e3:_includes/post.liquid > "$FIXED_TEMPLATES/post.liquid"
git -C "$CLONE" show 876fd81d301227bf7d35cfe952cbf73a889492e3:index.liquid > "$FIXED_TEMPLATES/index.liquid"
# cobalt 0.11.1's liquid engine errors on `page.data.is_post` when `data` is
# entirely absent from frontmatter ("Invalid index `is_post` for value
# Object({})"), unlike 0.12.2 (876fd81's own version) which tolerates it.
# Adding an explicit is_post: false is semantically identical to the real
# committed index.liquid (a non-post page) and only affects this transient
# working-tree copy used for the pre-876fd81 builds.
sed -i '' '/^title:/a\
data:\
  is_post: false
' "$FIXED_TEMPLATES/index.liquid"

# Every compiled cobalt version available, oldest first. Only these can be
# chosen - if none of them can build a commit, the script stops (FATAL)
# rather than guess.
AVAILABLE_VERSIONS=(0.5.0 0.7.1 0.7.3 0.7.5 0.11.1 0.12.2 0.15.11 0.16.4 0.17.5 0.18.0)

# The only two commits in this repo's entire history with real evidence of
# an explicit cobalt upgrade (an actual "upgrade cobalt" commit message).
# Force the version here regardless of whether an older one would still
# technically build - real evidence overrides the "stay old" default.
EXPLICIT_BUMPS=(
  "876fd81d301227bf7d35cfe952cbf73a889492e3:0.12.2"
  "91b7f4935088ee8136cdda49cfc1ed041ccfc9e4:0.18.0"
)

# Every deploy before this session's CI pipeline was manual (rsync/scp by
# hand), so a commit's git date isn't necessarily when its content actually
# went live. Override specific commits' backdated date here when there's
# outside evidence (e.g. archive.org) of the real deploy date.
DATE_OVERRIDES=(
  # 5a16403 ("Rename group housing post", git date 2022-05-22) merely
  # renamed posts/2022-02-group-housing.md -> 2022-02-keep-group-housing.md
  # in git 3.5 months after the fact - archive.org's 2022-02-03 snapshot
  # (https://web.archive.org/web/20220203121857/https://blog.yonathan.org/)
  # already links to the keep-group-housing.html URL, proving the renamed
  # file was live in production the same day as c422f4b, not in May.
  "5a164036cd0bdf4c0fefe3f750914b6f5398e9a7:2022-02-03T12:00:00-08:00"
)

version_index() {
  local v="$1" i
  for i in "${!AVAILABLE_VERSIONS[@]}"; do
    if [ "${AVAILABLE_VERSIONS[$i]}" == "$v" ]; then
      echo "$i"
      return 0
    fi
  done
  echo "-1"
}

cd "$CLONE"

if [ "$FULL" == "1" ] || ! git rev-parse --verify -q built-site >/dev/null; then
  git checkout -q -- . 2>/dev/null || true
  git clean -q -fdx -e .git
  git checkout -q master
  git branch -D built-site 2>/dev/null || true
  git checkout -q --orphan built-site
  git rm -rf -q . 2>/dev/null || true
  git commit -q --allow-empty -m "root (orphan base, no content)"
  : > "$PROCESSED"
  : > "$VERSION_LOG"
else
  git checkout -q built-site
fi
touch "$PROCESSED" "$VERSION_LOG"

# raw commit list, oldest to newest - no per-commit version baked in here,
# it's resolved dynamically in the loop below
mapfile -t RAW_SHAS < <(git rev-list --reverse origin/master)

# resume cur_idx from the last version actually used, if this is an
# incremental (non---full) run
cur_idx=0
last_ver=""
if [ -s "$VERSION_LOG" ]; then
  last_ver=$(tail -1 "$VERSION_LOG" | cut -d: -f2)
  resumed=$(version_index "$last_ver")
  if [ "$resumed" -ge 0 ]; then
    cur_idx="$resumed"
  fi
fi

BUILT_COUNT=0
SKIPPED_COUNT=0
ALREADY_COUNT=0

for sha in "${RAW_SHAS[@]}"; do
  shortsha="${sha:0:7}"

  if grep -qx "$sha" "$PROCESSED"; then
    ALREADY_COUNT=$((ALREADY_COUNT+1))
    continue
  fi

  bump_note=""
  for eb in "${EXPLICIT_BUMPS[@]}"; do
    if [ "${eb%%:*}" == "$sha" ]; then
      forced_idx=$(version_index "${eb##*:}")
      if [ "$forced_idx" -ge 0 ]; then
        cur_idx="$forced_idx"
        bump_note="

Also switches the cobalt build tool to ${eb##*:} here (real evidence: an
explicit \"upgrade cobalt\" commit) - some of this diff may be a tooling
side effect, not part of the source change above."
      fi
    fi
  done

  date_iso=$(git show -s --format=%aI "$sha")
  for override in "${DATE_OVERRIDES[@]}"; do
    if [ "${override%%:*}" == "$sha" ]; then
      date_iso="${override#*:}"
    fi
  done
  subject=$(git show -s --format=%s "$sha")

  build_ok=0
  ver=""
  while [ "$cur_idx" -lt "${#AVAILABLE_VERSIONS[@]}" ]; do
    ver="${AVAILABLE_VERSIONS[$cur_idx]}"
    cobalt_bin="$VBASE/$ver/bin/cobalt"
    if [ ! -x "$cobalt_bin" ]; then
      echo "FATAL: missing cobalt binary for $ver at $cobalt_bin"
      echo "  rebuild with: cargo install cobalt-bin@$ver --root '$VBASE/$ver' --force"
      echo "  (see comments at the top of this script for known compile fixes per era)"
      exit 1
    fi

    cd "$CLONE"
    git checkout -q "$sha"
    git clean -q -fdx -e .git

    # versions < 0.11.0 actually read .cobalt.yml (dest: "build"); 0.11.0+
    # ignore it (looks for _cobalt.yml instead) and default to _site/
    case "$ver" in
      0.5.0|0.7.1|0.7.3|0.7.5) out_dir="build" ;;
      *) out_dir="_site" ;;
    esac
    rm -rf _site build
    mkdir -p _includes _data "$out_dir"

    # cobalt < 0.11.0 reads .cobalt.yml and some versions (0.7.3+) strictly
    # reject duplicate YAML keys; this repo's .cobalt.yml has had a
    # duplicate `name:` key since the very first commit (never fixed until
    # this session's _cobalt.yml rewrite). Transiently drop the second
    # `name:` line before building on those versions only - working-tree
    # edit in this temp checkout, never touches the real historical commit.
    #
    # Readme.md is developer documentation, not blog content. Current
    # _cobalt.yml excludes it via `ignore:`, but that exclusion didn't
    # exist until 91b7f49. Add the same ignore entry to whatever config
    # each era actually reads, rather than just deleting the file - matches
    # how the real fix (91b7f49) did it.
    #
    # `.cobalt.yml` is only actually *read* by cobalt on versions that used
    # the "build" dest (< 0.11.0) - it stays present in the tree long after
    # that (deleted only at 91b7f49), but later versions silently ignore it
    # (they look for _cobalt.yml instead), so editing it has no effect
    # there.
    if [ "$out_dir" == "build" ] && [ -f .cobalt.yml ]; then
      awk '!( $0 ~ /^name:/ && seen++ )' .cobalt.yml > .cobalt.yml.tmp && mv .cobalt.yml.tmp .cobalt.yml
      if [ -f Readme.md ] && ! grep -q 'Readme.md' .cobalt.yml; then
        sed -i '' '/^ignore:/a\
  - Readme.md
' .cobalt.yml
      fi
    elif [ -f Readme.md ] && [ ! -f _cobalt.yml ]; then
      # versions between the .cobalt.yml->_cobalt.yml rename (0.11.0) and
      # the real _cobalt.yml fix (91b7f49) read no config file at all in
      # the real repo (silently defaulted) - a minimal ignore-only
      # _cobalt.yml is accepted alongside cobalt's other defaults on every
      # version tested (0.11.1 through 0.17.5).
      cat > _cobalt.yml <<'EOF'
ignore:
  - Readme.md
EOF
    fi

    if [ "$out_dir" == "_site" ]; then
      # index.liquid's body (not just its frontmatter) uses the old
      # top-level `posts` loop variable / post.yyyy / post.path accessors,
      # which 876fd81 replaced with collections.posts.pages /
      # post.data.yyyy / post.permalink. migrate_frontmatter.py only
      # rewrites frontmatter and preserves body exactly, so it can't fix
      # this one - swap in the real post-876fd81 template instead, same
      # transient-working-tree-only pattern.
      if [ -f index.liquid ] && head -1 index.liquid | grep -q '^extends:'; then
        cp "$FIXED_TEMPLATES/index.liquid" index.liquid
      fi
      extends_files=$(grep -l '^extends:' -r --include='*.md' --include='*.liquid' . 2>/dev/null || true)
      if [ -n "$extends_files" ]; then
        python3 "$MIGRATE_SCRIPT" $extends_files
      fi
      if [ -f _layouts/default.liquid ] && grep -q '^{% if is_post %}' _layouts/default.liquid; then
        cp "$FIXED_TEMPLATES/default.liquid" _layouts/default.liquid
        mkdir -p _includes
        cp "$FIXED_TEMPLATES/post.liquid" _includes/post.liquid
        rm -f _layouts/post.liquid
      fi
    fi

    set +e
    "$cobalt_bin" build > "$WORKDIR/build-$shortsha-$ver.log" 2>&1
    build_status=$?
    set -e
    if [ $build_status -ne 0 ]; then
      echo "$ver failed for $shortsha, escalating"
      cur_idx=$((cur_idx+1))
      continue
    fi
    git checkout -q -- . 2>/dev/null || true

    images_ok=0
    if [ -f _setup/build-images.js ]; then
      # build-images.js writes to a hardcoded ../<dest>/images/ path
      # (build/ pre-0.11.0, _site/ after) that must already exist; cobalt
      # itself only creates subdirectories that hold rendered pages, not
      # this asset dir.
      mkdir -p build/images _site/images
      (
        cd _setup
        if [ -f package-lock.json ]; then
          npm_install_cmd="npm ci"
        else
          npm_install_cmd="npm install"
        fi
        set +e
        $npm_install_cmd --ignore-scripts > "$WORKDIR/npm-$shortsha-$ver.log" 2>&1 &&
          npm run build-images >> "$WORKDIR/npm-$shortsha-$ver.log" 2>&1
        exit $?
      )
      images_ok=$?
    fi
    if [ "$images_ok" -ne 0 ]; then
      echo "build-images failed for $shortsha on $ver, escalating"
      cur_idx=$((cur_idx+1))
      continue
    fi

    if [ ! -d "$out_dir" ]; then
      echo "no $out_dir output for $shortsha on $ver, escalating"
      cur_idx=$((cur_idx+1))
      continue
    fi

    build_ok=1
    break
  done

  if [ "$build_ok" -ne 1 ]; then
    echo "FATAL: no available cobalt version (up to ${AVAILABLE_VERSIONS[-1]}) could build $shortsha"
    echo "  last attempt's log:"
    tail -60 "$WORKDIR/build-$shortsha-$ver.log" 2>/dev/null
    exit 1
  fi
  sync

  rsync -a --delete "$out_dir/" "$STAGE/"
  sync

  git checkout -q built-site
  find . -maxdepth 1 ! -name '.git' ! -name '.' -exec rm -rf {} +
  rsync -a "$STAGE/" ./
  git add -A

  # any version change - whether forced (EXPLICIT_BUMPS, already noted
  # above) or auto-escalated because the previous version genuinely failed
  # - mixes real source-diff content with tooling side effects (e.g.
  # different bundled markdown renderer versions reformatting unrelated
  # posts). Say so unless the explicit-bump note above already covers it.
  if [ -z "$bump_note" ] && [ -n "$last_ver" ] && [ "$ver" != "$last_ver" ]; then
    bump_note="

Also switches the cobalt build tool from $last_ver to $ver here (cobalt
$last_ver failed to build this commit's source) - some of this diff may
be a tooling side effect, not part of the source change above."
  fi
  last_ver="$ver"
  echo "$sha:$ver" >> "$VERSION_LOG"

  # git's own index diff is the authoritative "did content change" check -
  # avoids any bugs in a separately-computed content hash
  if git diff --cached --quiet; then
    echo "SKIP  $shortsha ($ver) - identical to previous build"
    SKIPPED_COUNT=$((SKIPPED_COUNT+1))
    echo "$sha" >> "$PROCESSED"
    continue
  fi

  commit_msg="Build $shortsha: $subject$bump_note"
  GIT_AUTHOR_DATE="$date_iso" GIT_COMMITTER_DATE="$date_iso" \
    git commit -q -m "$commit_msg" --author="$(git show -s --format='%an <%ae>' "$sha")"

  new_hash=$(git rev-parse HEAD)
  echo "BUILD $shortsha ($ver) -> built-site $new_hash"
  BUILT_COUNT=$((BUILT_COUNT+1))
  echo "$sha" >> "$PROCESSED"
done

cd "$CLONE"
git checkout -q built-site
echo ""
echo "=== DONE: $BUILT_COUNT built, $SKIPPED_COUNT skipped (identical), $ALREADY_COUNT already processed ==="
echo "To bring these commits into your real repo: git fetch '$CLONE' built-site:built-site"
git log --oneline built-site -5
