# Upgrading hyprlerp to a New Upstream Hyprland Release

`hyprlerp` keeps a small, feature-isolated commit stack on top of a tagged upstream
Hyprland release. Always rebase onto tagged releases (`v0.58.0`, `v0.58.1`, ...)
instead of merging `main`.

## 1. Check for newer upstream releases

```sh
compositor/bump-upstream.sh --check
```

Shows the current pin in `compositor/hyprlerp.lock`, how many commits `hyprlerp`
carries above it, and any newer upstream `v*` tags.

## 2. Rebase onto a target tag

Preview first:

```sh
compositor/bump-upstream.sh v0.58.0 --dry-run
```

Run the rebase, tests, and lockfile update on a staging branch (`hyprlerp-v0.58.0`,
leaving your current `hyprlerp` branch untouched):

```sh
compositor/bump-upstream.sh v0.58.0
```

`bump-upstream.sh` enables `git config rerere.enabled true`, creates `hyprlerp-<tag>`,
rebases `--onto <tag>`, builds and runs `hyprland_gtests`, runs `compositor/test.sh --regress`,
runs `hyprdecor` unit tests, and updates `compositor/hyprlerp.lock`.

## 3. Resolving conflicts

Most of the fork lives in standalone files (Liquid shaders, `Liquid.cpp`, unit and
`hyprtester` tests). When conflicts happen, they usually cluster in:

- `src/desktop/view/window/Window.cpp` / `Window.hpp`
- `src/layout/algorithm/floating/default/DefaultFloatingAlgorithm.cpp`
- `src/render/Renderer.cpp` / `ElementRenderer.cpp`
- `src/desktop/state/ViewHitTester.cpp` / `WindowFadeout.cpp`
- `src/protocols/XDGShell.cpp`

Resolve the conflict, continue the rebase, then resume verification and lock update:

```sh
git -C ../hyprlerp add <resolved-files>
git -C ../hyprlerp rebase --continue
compositor/bump-upstream.sh v0.58.0 --verify-only
```

## 4. Verify nested, install, and rebuild `hyprdecor`

Hyprland plugin headers change across minor releases, so always rebuild `hyprdecor`
after installing the bumped compositor:

```sh
compositor/run-nested.sh
git -C ../hyprlerp branch -f hyprlerp hyprlerp-v0.58.0 && git -C ../hyprlerp checkout hyprlerp
compositor/build.sh
../hyprdecor/build.sh
```

The live session keeps running on its old binaries until your next login.
