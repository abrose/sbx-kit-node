# sbx-kit-node

A schema 3 mixin layer of sbx-stack. It adds Node, npm, npx, corepack, pnpm and yarn to a sandbox on the base image
`sbx-stack-base`, and it gives the sandbox a `node_modules` of its own, so the sandbox and the Mac do not break each
other's installs. The base has no Node since version 1: every project that runs node, npm, npx or a JS tool lists
this kit.

**From the old base:** on `sbx-stack-base:0` Node 24 came from the base image. With this kit's default `lts`, a
project gets the newest LTS (Node 26 today) at its next create. Set `nodeVersion: "24"` to keep Node 24.

## What it does

- **Node from nodejs.org.** An install hook runs `sbx-node-install`: node, npm, npx and the headers go into `/usr`,
  and corepack comes through npm on Node 25 and newer. The arg `nodeVersion` is `lts` (default), a major such as `24`,
  or an exact version. The marker `/usr/local/lib/sbx-node/installed` holds the version; the log is
  `/var/log/sbx-node-install.log`. A sandbox made from a saved template keeps its version, or upgrades when `lts`
  moved on.
- **pnpm and yarn through corepack.** An install hook runs `corepack enable`: `pnpm`, `pnpx`, `yarn` and `yarnpkg`
  are shims of corepack on every Node. Each project gets the version that the `packageManager` field of its
  `package.json` names; with no field, corepack takes its own default (Yarn 1). The kit pins no version. The Yarn
  telemetry is off. Yarn 2 and newer ignore `HTTPS_PROXY` and would connect direct, which the sandbox blocks: the
  kit ships `/home/agent/.yarnrc.yml`, which sets `httpProxy` and `httpsProxy` from the env. `yarn` has no wrapper like `pnpm` (below): after the Mac makes a `node_modules` again, run
  `sbx-node-modules` before `yarn`.
- **The agent's own global packages.** `npm install -g` as `agent` goes to the npm prefix of the base image,
  `/usr/local/share/npm-global` (`NPM_CONFIG_PREFIX`, its `bin` is on `PATH`), not into `/usr`.
- **A separate `node_modules`.** `sbx-node-modules` looks for each `package.json` and `pnpm-workspace.yaml` of the
  workspace and mounts a folder of the VM disk over the `node_modules` folder beside it. In those folders the
  sandbox sees only its own Linux modules. The Mac's `node_modules` stay as they are, hidden from the sandbox.
- **The mounts repair themselves.** The helper runs at each start of the sandbox and before each `pnpm` call: the
  kit puts a small wrapper at `/usr/local/bin/pnpm`, in front of the shim of corepack.
- **The pnpm store** lands in `<workspace>/node_modules/.pnpm-store`, inside the mount. pnpm picks this place by
  itself. The store is on the VM disk and pnpm uses hard links.
- **Clone mode** (`workspace` with `clone: true`, a hub of `sbx-kit-repos` too): the workspace is a clone on a disk
  of its own in the VM, and the Mac's `node_modules` are not there. So the kit mounts nothing: `node_modules` are
  plain folders. pnpm puts its store at the root of that disk, `<workspace>/.pnpm-store`, also for a package one or
  more folders below the root. The helper adds `/.pnpm-store/` to `<workspace>/.git/info/exclude`, so the store
  does not make the tree dirty (`sbx-task rm` checks it). That exclude is in the sandbox's clone, not in the Mac's
  repo.

## Use it

```yaml
# sbxenv.yaml of a project
kits:
  - docker.io/sbx/claude:latest
  - git+https://github.com/OWNER/sbx-kit-node.git   # newest commit of main; add #ref=<40-hex sha> to keep one
sandboxOptions:
  template: sbx-stack-base:1
  pullPolicy: never
  skills: "off"
```

- A git source needs the sbx user setting `kit.allowedSources` to allow it.
- A local checkout also works: a path relative to the project file, or an absolute path. sbx does not expand `~` in
  a kit path: `~/workspace/...` fails with "kit path ... does not exist".

Then, in the sandbox:

```bash
pnpm install
```

## Args

| Arg | Default | Meaning |
|---|---|---|
| `nodeVersion` | `lts` | `lts`: the newest LTS. A major such as `24`: its newest release. An exact version such as `24.24.0`. Other values fail the create |
| `nodeDir` | `/usr` | Where node-gyp finds the Node headers (`/usr/include/node`), so it downloads none. The sandbox gets the value as `npm_config_nodedir`. Only `/usr` is allowed |
| `corepackDownloadPrompt` | `0` | `0`: corepack downloads the pinned package manager without a prompt. `1`: corepack asks first. The sandbox gets the value as `COREPACK_ENABLE_DOWNLOAD_PROMPT` |
| `yarnTelemetry` | `0` | Yarn 2 and newer send no telemetry: its POST to `telemetry.yarnpkg.com` would be blocked. The sandbox gets the value as `YARN_ENABLE_TELEMETRY`. Only `0` is allowed |
| `npmAudit` | `false` | `npm install` sends no audit: its POST to `registry.npmjs.org` would be blocked. The sandbox gets the value as `npm_config_audit`. Only `false` is allowed |

```yaml
kits:
  - docker.io/sbx/claude:latest
  - source: git+https://github.com/OWNER/sbx-kit-node.git
    args:
      nodeVersion: "24"          # or "lts", or "24.24.0"
```

### Where Node comes from

- The release list is `https://nodejs.org/dist/index.json`, the tarball is
  `https://nodejs.org/dist/<v>/node-<v>-linux-arm64.tar.xz`, and it is checked against
  `https://nodejs.org/dist/<v>/SHASUMS256.txt` (sha256) before it is unpacked.
- Node 24 ships corepack in its tarball. From Node 25 on the tarball has none, so the install hook adds corepack with
  `npm install -g corepack` (fact F58 in `sbx-kit-builder/docs/facts.md`: the newest LTS has `node`, `npm`, `npx`
  and no `corepack`).
- Everything the hook does goes to `/var/log/sbx-node-install.log`. Read it first when a create fails in this hook.
- A sandbox made from a saved template runs the install hook again. If the version is exactly the one in the marker,
  the hook ends with no network and logs `sbx-node: kept Node <v>`.
- `lts` and a major read `index.json` at each create, also at a create from a template, and may upgrade: a newer
  release of the line goes over the old one. The install rules are open during a create from a template (fact F59).
- When `nodejs.org` does not answer, a whole install (the marker and an executable `/usr/bin/node`) stays if it fits
  the arg: `lts` keeps any version, a major `N` keeps only a `vN.` release. The hook logs
  `sbx-node: kept Node <v>: nodejs.org did not answer` and ends 0. Otherwise the create fails. A list that arrives but
  names no release for the arg still fails. Each download has a time limit and two retries, so a stalled connection ends as a failed one.

## Network rules

| Phase | Hosts | Methods and paths |
|---|---|---|
| install | `nodejs.org` | `GET`, `HEAD`, `/dist/**` |
| install | `registry.npmjs.org` | `GET`, `HEAD` (corepack on Node 25 and later) |
| runtime | `registry.npmjs.org` | `GET`, `HEAD` |
| runtime | `registry.yarnpkg.com`, `repo.yarnpkg.com` | `GET`, `HEAD`: corepack downloads Yarn 1 from the first and Yarn 2+ from the second; Yarn takes its packages from the first, and a Yarn 1 lockfile names it in each `resolved` URL |

`nodejs.org` is closed at runtime. That is why `nodeDir` points node-gyp to the headers in `/usr/include/node`: a
native module builds from source with no download.

## The helper `sbx-node-modules`

```bash
sbx-node-modules
```

- It takes no arguments. It works on the workspace that sbx names in `WORKSPACE_DIR`.
- The startup hook runs it as root, and it then always exits 0, so a workspace that is not a Node project never
  blocks a sandbox. As `agent`, it calls itself again through `sudo`; this call fails if `sudo` refuses.
- The scan goes 4 levels deep: a package folder is found up to 3 folders below the workspace. The scan skips
  `node_modules` and each folder whose name starts with a dot.
- It keeps the modules in `/var/lib/sbx-node/modules/<hash of the package folder path>/`.
- It skips a `node_modules` that is a symlink or a file.
- It writes a line for each new mount and each skip to `/var/log/sbx-node-modules.log`.
- On a workspace of the VM disk (ext4, xfs, btrfs, overlay or tmpfs: clone mode) it mounts nothing. It adds
  `/.pnpm-store/` once to `.git/info/exclude` of the workspace repo, as `agent`, and skips that file when it is not
  a plain file.

## Limits

- **A package that the scan does not find has no mount.** This is a package deeper than 3 folders, or one in a dot
  folder. `pnpm install` in the sandbox then writes Linux modules into the Mac's `node_modules` of that package.
- **A mount goes away when the Mac deletes its `node_modules` and makes it again** (`rm -rf node_modules`,
  `git clean -fdx`) while the sandbox runs. The next `pnpm` call in the sandbox puts the mount back, with the
  sandbox's modules. A tool that you start without pnpm in that gap, for example `node` direct, sees the Mac's
  modules. Run `sbx-node-modules` first in that case.
- A new sandbox starts with empty `node_modules`. Run `pnpm install` once. The modules survive stop and start, and
  they go away with the sandbox.
- If a package folder has no `node_modules` on the Mac, the helper makes an empty one as the mount point. The empty
  folder is visible on the Mac.
- Build output outside `node_modules` (`dist`, `.astro`, caches) is still shared with the Mac.
- The base image has no `mount` command. The recipe ships a static busybox at `/usr/local/lib/sbx-node/busybox` for
  the bind mounts.

## Check

```bash
sbx kit validate .
bash tests/check.sh
```

The check creates the sandboxes `check-node` and `check-node-empty` from the project files in `tests/` on the base
image `sbx-stack-base`, asserts with `sbx exec` and on the Mac, and removes them. Then it makes a hub in
`tests/.clone/` (a git repo with a package one folder below its root) and checks clone mode in `check-node-clone`.
Run `build.sh` in `sbx-stack-base` first, and keep the name `sbx-kit-node` for the checkout: the sandbox names come
from it. In `check-node` the check also runs Yarn 1 and Yarn 4 through corepack, builds `bufferutil` from source with
node-gyp, and installs a global package as `agent`. A second sandbox, `check-node-24` (`tests/sbxenv-24.yaml`,
`nodeVersion: "24.24.0"`), checks the fixed version and the same shims, builds `bufferutil` too, and is saved as the template `check-node:tpl`; a sandbox
from that template (`check-node-tpl`, `tests/from-template.yaml`) proves the "kept" path. A second sandbox from it
(`check-node-up`, `nodeVersion` `lts`) proves the upgrade: the newest LTS goes over Node 24, and the stray files
planted in the old Node's folders are gone. In `check-node`, with `nodejs.org` closed, `sbx-node-install` keeps the
Node for `lts` and its major, and fails for another major. The check takes about 10 minutes.

## License

MIT, see `LICENSE`.
