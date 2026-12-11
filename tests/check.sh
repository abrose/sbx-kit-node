#!/usr/bin/env bash
# The single-quoted check commands expand in the sandbox's shell, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
dir=$(basename "$repo")
name=check-${dir#sbx-kit-}
empty_name=$name-empty
clone_name=$name-clone
env_file=$repo/tests/sbxenv.yaml
empty_env_file=$repo/tests/sbxenv-empty.yaml
name24=$name-24
tpl_name=$name-tpl
up_name=$name-up
env_file_24=$repo/tests/sbxenv-24.yaml
env_file_tpl=$repo/tests/from-template.yaml
template=check-node:tpl
clone_dir=$repo/tests/.clone
clone_env_file=$clone_dir/sbxenv.yaml
ws=$repo/tests/ws
# the sandbox that check runs its commands in
target=$name
helper_log=/var/log/sbx-node-modules.log
install_log=/var/log/sbx-node-install.log
log=$(mktemp)
fails=0
# The policy log of sbx is kept for the sandbox name, over each remove and create: only entries from now on count.
started=$(date +%FT%T)

remove_sandbox() {
  local n=$1
  shift
  sbx env rm --force --no-input --name "$n" "$@" >/dev/null 2>&1 || true
}

cleanup() {
  remove_sandbox "$name" "$env_file"
  remove_sandbox "$empty_name" "$empty_env_file"
  remove_sandbox "$tpl_name" "$env_file_24" "$env_file_tpl"
  remove_sandbox "$up_name" "$empty_env_file" "$env_file_tpl"
  remove_sandbox "$name24" "$env_file_24"
  sbx template rm --force "$template" >/dev/null 2>&1 || true
  [ ! -f "$clone_env_file" ] || remove_sandbox "$clone_name" "$clone_env_file"
  rm -rf "$clone_dir"
  rm -rf "$ws/packages/d" "$ws/packages/e"
  rm -f "$ws/node_modules/MAC_MARKER" "$ws/packages/a/node_modules/MAC_MARKER"
  find "$ws" -name node_modules -type d -empty -delete
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <command>: the command runs in the sandbox, in the workspace
check() {
  local what=$1
  shift
  if sbx exec "$target" sh -c "$*" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# log_count <sandbox> <text>: how many lines of the install log hold this text
log_count() {
  sbx exec "$1" sh -c "grep -cF '$2' $install_log || true" 2>>"$log" | tr -d ' \r\n'
}

# one_more <what> <sandbox> <text> <count before>: the create added exactly one line with this text to the log
one_more() {
  local after
  after=$(log_count "$2" "$3")
  if [ "$after" = $(($4 + 1)) ]; then
    pass "$1"
  else
    fail "$1 ($4 before, $after after)"
  fi
}

# show_log <sandbox>: the lines of the install log, as evidence in the output of the check
show_log() {
  echo "install log of $1:"
  sbx exec "$1" cat "$install_log" 2>>"$log" | sed 's/^/  /' || true
}

# native_checks <label>: a native module must build from source with the headers of /usr and no download from
# nodejs.org (closed at runtime). The build output proves it: a prebuilt binary lives in prebuilds/, never in
# build/Release.
native_checks() {
  check "$1: a native module builds from source and loads" \
    'd=$(mktemp -d) && cd "$d" && npm init -y >/dev/null &&
     npm_config_build_from_source=true npm install bufferutil --foreground-scripts >/tmp/bufferutil.log 2>&1 &&
     node -e "require(\"bufferutil\")" && echo "$d" >/tmp/bufferutil.dir'
  check "$1: the module was compiled by node-gyp, not taken prebuilt" \
    'grep -q "gyp info ok" /tmp/bufferutil.log && test -f "$(cat /tmp/bufferutil.dir)/node_modules/bufferutil/build/Release/bufferutil.node"'
}

# shim_check <label>: pnpm, pnpx, yarn and yarnpkg are the shims of the installed corepack, on every Node
shim_check() {
  check "$1: pnpm, pnpx, yarn and yarnpkg are shims of corepack" \
    'for c in pnpm pnpx yarn yarnpkg; do
       [ "$(readlink -f /usr/bin/$c)" = /usr/lib/node_modules/corepack/dist/$c.js ] || exit 1
     done'
}

# create <name> <project file> [more files merged over it]
create() {
  local n=$1
  shift
  if ! sbx env create --force --no-input --name "$n" "$@" >"$log" 2>&1; then
    tail -20 "$log"
    echo "FAIL create $n"
    exit 1
  fi
}

mkdir -p "$ws/node_modules" "$ws/packages/a/node_modules"
touch "$ws/node_modules/MAC_MARKER" "$ws/packages/a/node_modules/MAC_MARKER"

# The newest LTS, worked out on the Mac with the kit's own resolver.
newest_lts=$(curl -fsS https://nodejs.org/dist/index.json | "$repo/files/usr/local/lib/sbx-node/node-version" lts)

create "$name" "$env_file"

check "the sandbox runs on the base image" test -f /usr/local/share/sbx-stack/VERSION
check "node is the newest LTS" "[ \"\$(node --version)\" = \"$newest_lts\" ]"
check "node, npm, npx, corepack are in /usr/bin" \
  'for c in node npm npx corepack; do [ "$(command -v $c)" = /usr/bin/$c ] || exit 1; done'
check "the marker names the installed version" '[ "$(cat /usr/local/lib/sbx-node/installed)" = "$(node --version)" ]'
check "node-gyp finds the headers with no download" '[ "$npm_config_nodedir" = /usr ] && test -f /usr/include/node/node.h'
check "the Node files and the folders of /usr belong to root" \
  'for p in /usr/bin /usr/lib /usr/include /usr/bin/node /usr/lib/node_modules/npm; do [ "$(stat -c %u "$p")" = 0 ] || exit 1; done'
check "the install log has a line of the install" 'grep -q "^sbx-node: " /var/log/sbx-node-install.log'
# The install rules are closed now, so an exact version that is there must end with no network and say "kept".
mac "the same exact version is kept with no network" sbx exec -u root "$name" sh -c \
  'sbx-node-install "$(node --version | cut -c2-)" && grep -q "^sbx-node: kept Node $(node --version)$" /var/log/sbx-node-install.log'
# lts and a major read index.json, which nodejs.org does not answer now: a whole install that fits the spec stays.
mac "with nodejs.org closed, lts keeps the whole Node and ends 0" sbx exec -u root "$name" sh -c \
  'v=$(node --version) && out=$(timeout 300 sbx-node-install lts) &&
   printf "%s\n" "$out" | grep -qxF "sbx-node: kept Node $v: nodejs.org did not answer" &&
   [ "$(node --version)" = "$v" ] && [ "$(cat /usr/local/lib/sbx-node/installed)" = "$v" ]'
mac "with nodejs.org closed, the major of the Node keeps it" sbx exec -u root "$name" sh -c \
  'v=$(node --version) && out=$(timeout 300 sbx-node-install "$(echo "$v" | cut -d. -f1 | cut -c2-)") &&
   printf "%s\n" "$out" | grep -qxF "sbx-node: kept Node $v: nodejs.org did not answer" && [ "$(node --version)" = "$v" ]'
mac "with nodejs.org closed, another major fails and leaves the Node" sbx exec -u root "$name" sh -c \
  'v=$(node --version) && ! out=$(timeout 300 sbx-node-install 1) &&
   printf "%s\n" "$out" | grep -qxF "sbx-node: cannot read https://nodejs.org/dist/index.json and no whole Node for '"'1'"' is there" &&
   [ "$(node --version)" = "$v" ] && [ "$(cat /usr/local/lib/sbx-node/installed)" = "$v" ]'
check "pnpm is the pinned version" '[ "$(pnpm --version)" = 12.16.1 ]'
check "pnpm is the wrapper over the shim of corepack" \
  '[ "$(command -v pnpm)" = /usr/local/bin/pnpm ] && test -x /usr/bin/pnpm'
check "the corepack prompt is off" '[ "$COREPACK_ENABLE_DOWNLOAD_PROMPT" = 0 ]'
shim_check lts
check "the Yarn telemetry is off" '[ "$YARN_ENABLE_TELEMETRY" = 0 ]'
check "npm install sends no audit" '[ "$npm_config_audit" = false ]'
check "the Yarn config of agent names the proxy" \
  '[ "$(stat -c %U:%a ~/.yarnrc.yml)" = agent:644 ] && grep -qF "httpsProxy: \"\${HTTPS_PROXY:-}\"" ~/.yarnrc.yml'
check "yarn 1 works: corepack downloads it, and it installs a package" \
  'd=$(mktemp -d) && cd "$d" && echo "{\"name\":\"y1\",\"private\":true,\"packageManager\":\"yarn@1.22.22\"}" >package.json &&
   [ "$(yarn --version)" = 1.22.22 ] && yarn add is-number@7.0.0 && test -f node_modules/is-number/package.json'
# Yarn 4 ignores the proxy env and takes the proxy from ~/.yarnrc.yml: without it the install is blocked.
check "yarn 4 works: corepack downloads it, and it installs a package" \
  'd=$(mktemp -d) && cd "$d" && echo "{\"name\":\"y4\",\"private\":true,\"packageManager\":\"yarn@4.5.3\"}" >package.json &&
   [ "$(yarn --version)" = 4.5.3 ] && YARN_NODE_LINKER=node-modules yarn add is-number@7.0.0 &&
   test -f node_modules/is-number/package.json'
check "pnpx starts" 'cd /tmp && pnpx --version'
native_checks lts
# The agent's own global packages go to the npm prefix of the base image, on its PATH, not into /usr.
check "the agent installs a global package into the npm prefix of the base" \
  'npm install -g semver@7.6.3 && [ "$(command -v semver)" = "$NPM_CONFIG_PREFIX/bin/semver" ] &&
   [ "$(semver -r ">=1" 1.2.3)" = 1.2.3 ] && test ! -e /usr/bin/semver'
all_mounts='findmnt node_modules && findmnt packages/a/node_modules && findmnt "packages/b c/node_modules"'
check "each package has its mount" "$all_mounts"
check "a pnpm-workspace.yaml without package.json has its mount" findmnt sub/node_modules
check "the sandbox does not see the Mac's modules" \
  '! test -e node_modules/MAC_MARKER && ! test -e packages/a/node_modules/MAC_MARKER'
check "pnpm install works" \
  'pnpm install --frozen-lockfile && test -f node_modules/is-number/package.json && test -e packages/a/node_modules/is-odd'
check "the pnpm store is inside the mount" \
  'case "$(pnpm store path)" in "$PWD"/node_modules/.pnpm-store/*) ;; *) exit 1 ;; esac'
check "pnpm uses hard links" \
  '[ "$(stat -c %h node_modules/.pnpm/is-number@7.0.0/node_modules/is-number/index.js)" -gt 1 ]'
mac "the Mac does not see the sandbox's modules" test ! -e "$ws/node_modules/is-number"
mac "the Mac's modules are untouched" test -f "$ws/node_modules/MAC_MARKER" -a -f "$ws/packages/a/node_modules/MAC_MARKER"

for round in 1 2 3; do
  sbx stop "$name" >>"$log" 2>&1
  check "stop and start $round: each mount is back once, the modules are still there" \
    "$all_mounts"' && [ "$(findmnt -n node_modules | wc -l)" -eq 1 ] && test -f node_modules/is-number/package.json'
done

rm -rf "$ws/packages/a/node_modules"
mkdir "$ws/packages/a/node_modules"
touch "$ws/packages/a/node_modules/MAC_MARKER"
check "the Mac makes its node_modules again: the next pnpm call puts the mount and the modules back" \
  'pnpm --version && findmnt packages/a/node_modules && ! test -e packages/a/node_modules/MAC_MARKER && test -e packages/a/node_modules/is-odd'
check "the helper takes no path argument" '! sbx-node-modules /tmp && ! findmnt /tmp/node_modules'

mkdir -p "$ws/packages/d" "$ws/packages/e"
echo '{"name":"d","private":true}' >"$ws/packages/d/package.json"
echo '{"name":"e","private":true}' >"$ws/packages/e/package.json"
ln -s ../a "$ws/packages/e/node_modules"
check "the helper runs by hand as agent" sbx-node-modules
check "a new package gets a mount, the old mounts keep their content" \
  'findmnt packages/d/node_modules && test -f node_modules/is-number/package.json && [ "$(findmnt -n node_modules | wc -l)" -eq 1 ]'
check "a symlinked node_modules is skipped and logged" \
  "! findmnt packages/e/node_modules && grep -q 'skip .*packages/e/node_modules' $helper_log"

show_log "$name"

# The policy log, entries of this run only. pnpm install asked the npm registry on purpose: its entry proves that the
# log of this run is not empty. The installer runs above asked nodejs.org on purpose: the proxy must have refused it.
# The Claude kit's own apt refresh is blocked in every sandbox (plain HTTP, and on sbx v0.55.0 its lookup
# _http._tcp.gateway.docker.internal); every other blocked host is a finding.
policy=$(sbx policy log "$name" --json --limit 0 2>>"$log" || true)
if jq -e --arg started "$started" \
  '[.allowed[]? | select(.last_seen >= $started) | .host] | index("registry.npmjs.org:443") != null' \
  <<<"$policy" >/dev/null 2>&1; then
  pass "the policy log of this run allowed the npm registry"
else
  fail "the policy log of this run allowed the npm registry"
fi
if jq -e --arg started "$started" \
  '[.blocked[]? | select(.last_seen >= $started) | .host] | index("nodejs.org:443") != null' \
  <<<"$policy" >/dev/null 2>&1; then
  pass "the policy log of this run refused nodejs.org at runtime"
else
  fail "the policy log of this run refused nodejs.org at runtime"
fi
blocked=$(jq -r --arg started "$started" '[.blocked[]? | select(.last_seen >= $started) | .host
  | select(. != "deb.debian.org:80" and . != "dhi.io:80" and . != "_http._tcp.gateway.docker.internal"
    and . != "nodejs.org:443")]
  | unique | join(" ")' <<<"$policy" 2>>"$log" || true)
if [ -z "$blocked" ]; then
  pass "the network policy blocks nothing the kit needs"
else
  fail "the network policy blocks: $blocked"
fi

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox "$name" "$env_file"
mac "the Mac's modules survive the remove" test -f "$ws/node_modules/MAC_MARKER" -a -f "$ws/packages/a/node_modules/MAC_MARKER"

create "$empty_name" "$empty_env_file"
if sbx exec "$empty_name" grep -q 'no package.json' "$helper_log" >>"$log" 2>&1; then
  pass "a workspace without package.json starts, the helper logs it"
else
  fail "a workspace without package.json starts, the helper logs it"
fi

# Clone mode: the workspace is a clone on its own disk of the VM (F23, F57), so the Mac's node_modules are not there
# and the kit mounts nothing. pnpm puts its store at the root of that disk, the workspace root: the layout of a hub,
# with the package one folder below the root. git of the clone must ignore the store.
rm -rf "$clone_dir"
mkdir -p "$clone_dir/hub/app"
git -C "$clone_dir/hub" init -q -b main
printf '%s\n' '{"name":"app","private":true,"packageManager":"pnpm@12.16.1","dependencies":{"is-number":"7.0.0"}}' \
  >"$clone_dir/hub/app/package.json"
printf 'node_modules/\npnpm-lock.yaml\n' >"$clone_dir/hub/.gitignore"
git -C "$clone_dir/hub" add -A
git -C "$clone_dir/hub" -c commit.gpgsign=false -c user.name=check -c user.email=check@example.invalid commit -q -m hub
printf '%s\n' 'schemaVersion: "1"' 'agent: claude' 'kits:' '  - docker.io/sbx/claude:latest' \
  "  - \"$repo\"" 'sandboxOptions:' '  template: sbx-stack-base:1' '  pullPolicy: never' '  skills: "off"' \
  'workspace:' '  path: ./hub' '  clone: true' >"$clone_env_file"
create "$clone_name" "$clone_env_file"
target=$clone_name
check "clone: the workspace is on the VM disk" '! findmnt -n -o FSTYPE -T . | grep -qx virtiofs'
check "clone: the helper mounts nothing and logs it" "grep -q 'workspace on the VM disk, no mounts' $helper_log"
check "clone: pnpm install works one folder below the root, with no mount" \
  'cd app && pnpm install && test -f node_modules/is-number/package.json && ! mountpoint -q node_modules'
check "clone: the pnpm store is at the workspace root" \
  'case "$(cd app && pnpm store path)" in "$PWD"/.pnpm-store/*) ;; *) exit 1 ;; esac'
check "clone: pnpm uses hard links" \
  '[ "$(stat -c %h app/node_modules/.pnpm/is-number@7.0.0/node_modules/is-number/index.js)" -gt 1 ]'
check "clone: git ignores the store, the tree is clean" \
  'git check-ignore -q .pnpm-store/ && [ -z "$(git status --porcelain)" ]'
sbx stop "$clone_name" >>"$log" 2>&1
check "clone: after a stop and start the exclude holds the store once" \
  'pnpm --version >/dev/null && [ "$(grep -cxF /.pnpm-store/ .git/info/exclude)" -eq 1 ]'
check "clone: the exclude belongs to agent" '[ "$(stat -c %U .git/info/exclude)" = agent ]'
check "clone: a FIFO as the exclude does not block the helper" \
  "rm .git/info/exclude && mkfifo .git/info/exclude && timeout 20 sbx-node-modules \
  && grep -q 'is not a plain file' $helper_log && rm .git/info/exclude"

# An exact old version: Node 24 ships its own corepack, and a native module must build from source with the headers
# of /usr and no download from nodejs.org (closed at runtime).
create "$name24" "$env_file_24"
target=$name24
check "24: node is v24.24.0" '[ "$(node --version)" = v24.24.0 ]'
check "24: corepack is the one of Node 24" \
  '[ "$(readlink -f /usr/bin/corepack)" = /usr/lib/node_modules/corepack/dist/corepack.js ]'
shim_check 24
native_checks 24

# A sandbox from a template keeps the VM disk and runs every install hook again. Two creates from the template of the
# Node 24 sandbox: the same exact version keeps Node with no network, and lts installs the newest LTS over it. The
# install hosts are open during a create from a template (F59), so the upgrade can download.
# The template carries the install log, so each log line is counted before the save and after the create.
# A stray file in each folder that remove_old_install deletes: the upgrade must take it away.
old_files='/usr/lib/node_modules/npm/sbx-old-file /usr/lib/node_modules/corepack/sbx-old-file /usr/include/node/sbx-old-file'
mac "24: a stray file in each folder of the old Node (planted)" sbx exec -u root "$name24" sh -c "touch $old_files"
kept_before=$(log_count "$name24" "sbx-node: kept Node v24.24.0")
downloads_before=$(log_count "$name24" "sbx-node: downloading Node $newest_lts")
sbx stop "$name24" >>"$log" 2>&1
sbx template rm --force "$template" >>"$log" 2>&1 || true
mac "24: the sandbox is saved as a template" sbx template save "$name24" "$template"
create "$tpl_name" "$env_file_24" "$env_file_tpl"
target=$tpl_name
one_more "template: the create added one kept line" "$tpl_name" "sbx-node: kept Node v24.24.0" "$kept_before"
check "template: node is still v24.24.0" '[ "$(node --version)" = v24.24.0 ]'
show_log "$tpl_name"
remove_sandbox "$tpl_name" "$env_file_24" "$env_file_tpl"

# The upgrade: lts over the older Node 24 of the template.
create "$up_name" "$empty_env_file" "$env_file_tpl"
target=$up_name
mac "upgrade: the newest LTS is not the Node of the template" test "$newest_lts" != v24.24.0
one_more "upgrade: the create added one download line of $newest_lts" "$up_name" \
  "sbx-node: downloading Node $newest_lts" "$downloads_before"
check "upgrade: node is the newest LTS" "[ \"\$(node --version)\" = \"$newest_lts\" ]"
check "upgrade: the marker names it" "[ \"\$(cat /usr/local/lib/sbx-node/installed)\" = \"$newest_lts\" ]"
check "upgrade: node, npm, npx, corepack are in /usr/bin" \
  'for c in node npm npx corepack; do [ "$(command -v $c)" = /usr/bin/$c ] || exit 1; done'
check "upgrade: npm, corepack and pnpm work" \
  'npm --version && corepack --version && test -x /usr/bin/pnpm && cd /tmp && pnpm --version'
shim_check upgrade
check "upgrade: the stray files of the old Node are gone" "for f in $old_files; do ! test -e \$f || exit 1; done"
check "upgrade: the Node files belong to root" \
  'for p in /usr/bin/node /usr/lib/node_modules/npm /usr/lib/node_modules/corepack /usr/include/node; do
     [ "$(stat -c %u "$p")" = 0 ] || exit 1; done'
show_log "$up_name"
remove_sandbox "$up_name" "$empty_env_file" "$env_file_tpl"
mac "the template is removed" sbx template rm --force "$template"

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox "$name24" "$env_file_24"

[ "$fails" -eq 0 ]
