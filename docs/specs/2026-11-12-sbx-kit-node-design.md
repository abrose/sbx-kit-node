# sbx-kit-node, version 0.1: design

Date: 2026-11-12. State: approved by the owner on 2026-11-12, built as version 0.1.0.

The build differs from this design in some points. The table below lists them, and it wins over the text after it.

## What the build found (2026-11-12, sbx v0.53.0)

| Point | Result |
|---|---|
| How the startup hook learns the workspace path | sbx sets `WORKSPACE_DIR`. The hook names it in its `env:` list |
| A bind mount over a workspace folder | Works. The Mac's folder stays untouched. The VM folder survives stop and start; the mount does not, so the startup hook mounts again |
| The `mount` command | The image has none. The recipe ships `busybox-static` at `/usr/local/lib/sbx-node/busybox` |
| The helper by hand | `agent` has `sudo` without a password. The helper calls itself through `sudo -n` |
| Goal 4, the store | Changed. Hard links do not cross mount points, so a store in `/var/lib/sbx-node/store` would make pnpm copy each file. pnpm puts the store in `<workspace>/node_modules/.pnpm-store` by itself, inside the mount. The kit sets no `store-dir` |
| Finding `package.json` | `find`, not git: the workspace of the check has no `.git` folder. Depth 4; `node_modules` and dot folders are skipped |
| The Mac makes a `node_modules` again while the sandbox runs | The mount on it goes away. A wrapper at `/usr/local/bin/pnpm` runs the helper before each pnpm call, so the mount and the sandbox's modules come back |
| The helper's arguments | None. It works only on `WORKSPACE_DIR`, so a mount by hand is always one that the next start makes again |
| A pnpm workspace root with no `package.json` | The scan also matches `pnpm-workspace.yaml` |
| `COREPACK_ENABLE_DOWNLOAD_PROMPT` | Schema 3 has no environment capability. An arg with `env:` exports the variable (spec section 6) |

## Intent

`pnpm install` works in every sandbox of a Node project on `sbx-stack-base`, and the sandbox and the Mac do not
break each other's `node_modules`. The first user is a website project, a pnpm workspace that
pins `pnpm@12.16.1` in `packageManager`.

## Facts (checked 2026-11-12, `sbx-stack-base:good`)

- The image has node v24.22.1, npm 11.21.1 and corepack 0.36.0 from the parent `docker/sbx-kit-claude`. It has no
  pnpm.
- corepack 0.36.0 downloads and runs pnpm 12.16.1 (probe in a plain container). The old lesson "corepack is too old
  for pnpm 11" no longer holds.
- `/usr/bin` belongs to root. The default user is `agent`.
- The sandbox mounts the workspace at the same absolute path as on the Mac (F8). Both sides write `node_modules`
  into it, with binaries for different systems.

## Goals

1. `pnpm` is on the `PATH`. Each project gets the pnpm version that its `packageManager` field names.
2. corepack never prompts for a download.
3. The sandbox has its own `node_modules` for the workspace root and for each workspace package. The Mac's
   `node_modules` folders stay as they are.
4. The pnpm store is on the VM disk, on the same filesystem as the sandbox's `node_modules`, so pnpm uses hard links.
5. `tests/check.sh` proves goals 1 to 4 in a real sandbox.

## Non-goals

- A Node version for each project. The kit uses the node of the image. A later version can add an arg.
- Separate build output (`dist`, `.astro`, caches outside `node_modules`).
- npm, yarn or bun support beyond what the image has.
- A GitHub repo. The repo stays local until the owner says otherwise.

## Anti-goals

- A kit that pins one global pnpm version and ignores the pin of the project.
- A hook that deletes or changes a `node_modules` folder of the Mac.
- An install or startup hook that blocks the sandbox when the workspace is not a Node project.

## Approaches

| Approach | Trade-off | Result |
|---|---|---|
| Bind-mount a VM-disk folder over each `node_modules` at startup | Works for each sandbox with no change to the project. A new workspace package needs one helper call. A new sandbox needs one `pnpm install` | **picked by the owner** |
| The sandbox works in its own git worktree | Also separates build output, but it is a rule for how sandboxes are made, not a kit | not picked |
| A renamed modules folder for pnpm | Node resolves only `node_modules`; tools break | rejected |
| Move only the pnpm virtual store | The top-level links in `node_modules` still clash | rejected |
| `npm install -g pnpm` in place of corepack | One global version; ignores `packageManager` | rejected |

## Design

Repo: `~/workspace/docker-sbx/sbx-kit-node`, copied from `templates/mixin/` of the kit-builder skill.

```text
sbx-kit-node/
├── node.yaml              # descriptor
├── node.dockerfile        # recipe: ships the helper script
├── files/usr/local/bin/sbx-node-modules
├── tests/sbxenv.yaml
├── tests/check.sh
├── tests/ws/              # fixture: a small pnpm workspace with a packageManager pin
└── README.md
```

1. **pnpm.** An install hook, `user: "0"`, "check, then install": `test -x /usr/bin/pnpm || corepack enable pnpm`.
2. **No prompt.** `COREPACK_ENABLE_DOWNLOAD_PROMPT=0` is set for login shells and for the agent (builder's call:
   `/etc/profile.d`, `/etc/environment`, or both; the check asserts it through `sbx exec`).
3. **The mounts.** The helper `sbx-node-modules` runs as root in a startup hook and by hand:
   - it finds each `package.json` that git tracks in the workspace (this skips `node_modules`);
   - for each one it makes `/var/lib/sbx-node/modules/<path-hash>/` (owned by `agent`) and bind-mounts it over
     `<dir>/node_modules`; it makes the mount point if it is missing;
   - it skips a path that is already a mount point, so it is idempotent;
   - it never removes or writes inside an existing `node_modules` of the workspace;
   - if the workspace has no tracked `package.json`, or a mount fails, it logs one line and exits 0.
4. **The store.** pnpm's `store-dir` points to `/var/lib/sbx-node/store`, set outside the workspace (builder's
   call: a global pnpm config file or `npm_config_store_dir`). The project's `.npmrc` is not changed.
5. **Network.** Runtime rule: `registry.npmjs.org`, `GET` and `HEAD`. corepack and pnpm fetch from it. The check
   reads `sbx policy log` and the builder adds a host only when a blocked line proves the need.

## Left to the builder, each proved by a failing check first

- **How the startup hook learns the workspace path.** Hook env is deny by default. Candidates: an env name in the
  hook's `env:` list, or the mount table.
- **A bind mount over a folder of the workspace mount works**, and survives stop and start through the startup hook.
  If it does not work, stop and come back to the owner: the approach changes.
- **An agent can call the helper by hand** (sudo in the sandbox, or a narrow sudoers line that the recipe ships).
- **Hard links** from the store into the mounted `node_modules` (same filesystem).

## The check asserts

1. `pnpm --version` in the fixture prints the pinned version, with no prompt.
2. After `pnpm install` in the fixture, a file made in the sandbox's `node_modules` does not exist in the Mac's
   fixture folder, and a marker file that the check put into the Mac's `node_modules` before the create is still
   there after the remove.
3. Each workspace package of the fixture has its own mount.
4. After `sbx stop` and `sbx start`, the mounts are back and the installed packages are still there.
5. `sbx policy log check-node` has no blocked line for `registry.npmjs.org`.
6. No `check-` sandbox is left.
