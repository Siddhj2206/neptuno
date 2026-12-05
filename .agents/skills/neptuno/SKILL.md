---
name: neptuno
description: >-
  Neptuno's rules: manifests, unit enablement, the overlay, PAM, Nix and nx,
  and the pitfalls already paid for. Use when changing a package, a unit, a
  file under system_files/, or anything on the desktop or Nix path.
---

# neptuno

The rules that keep the image from drifting back into patterns that broke.
`overview` says where a change goes; this skill says how to make it safely.

## Manifests are the declaration of record

`build/packages/*.toml` carries packages, removals, repositories and systemd
enablement. Nothing installs or enables anything that is not declared there.

| File | Contents |
|---|---|
| `base.toml` | shells, CLI glue, power, containers, networking, Nix, Tailscale, topgrade |
| `desktop.toml` | niri, greetd, portals, keyring, theming, input, what Triton runs; the `duxlabs/dux-repo` COPR (ghostty) |
| `hardware.toml` | the Zenbook: asusctl, fingerprint |
| `devlibs.toml` | the host compilers (gcc, clang, make, pkgconf); `-devel` packages come from `nx add` |
| `removals.toml` | packages removed from the base, and base units disabled |

`10-packages.sh` applies every package section; `40-services.sh` applies
every `[services]` and `[[wants]]`. Schema: `[remove].packages`,
`[fedora].packages`, `["copr:<owner>/<project>"].packages` (plus `.deps`, the
only other names that COPR may supply), `["third-party:<id>"]` with
`repo_url`/`repo_id`/`repo_file`/`packager`, `[services].system` / `.user` /
`.disabled`, and `[[wants]]` (`scope`, `target`, `units`) for a unit linked
into one target instead of enabled globally. `build/scripts/read-packages` is
the reader and `build/scripts/package-lib.sh` holds the `install_*`,
`remove_*`, `assert_*` and `enable_*` helpers.

Versions float: COPRs prune old builds within weeks, so a pin would break the
daily build. The CI boot test is the gate (doc/product.md R1). The exception is
`nx-bootc` (below), whose pin Renovate moves.

## Enablement policy

Enable explicitly, never by applying presets, and never mask.

- `10-packages.sh` snapshots the base's enabled set to
  `/var/tmp/neptuno-units.before` before any package installs.
- `40-services.sh` is the only enablement pass, and writes a preset file with
  the same choices so a machine's first-boot preset run agrees with it.
- `90-cleanup.sh` runs `build/scripts/systemd-units check` against every
  manifest and fails if a unit is enabled that the snapshot and manifests do
  not name. That catches RPM scriptlets and overlay `.wants` symlinks.
- `systemctl preset-all`, a `/dev/null` mask and a build-time `systemctl
  enable` outside a manifest each bypass that audit; disable through
  `[services].disabled` instead.

## Consumption rules that are easy to get wrong

- **Flathub**: ship the pinned `/etc/flatpak/remotes.d/flathub.flatpakrepo`
  descriptor (`20-overlay.sh` fetches and hashes it). A build-time
  `flatpak remote-add` writes to `/var`, which cleanup deletes, so the image
  would ship with no remote.
- **ghostty comes from `duxlabs/dux-repo`**: Fedora doesn't package it and
  the `scottames/ghostty` COPR stops at Fedora 44. dux-repo also rebuilds
  Fedora packages (greetd, xwayland-satellite), which is
  why each COPR section is limited to the names it lists plus `.deps`.
- **Nothing from `/nix` on PATH but nx's shims**: nx 1.0's tool tier exposes
  commands as shims in `/var/lib/nx/current/bin`, appended after `/usr/bin`
  by nx's own `profile.d`, `vendor_conf.d` and `environment.d` files, so an
  image command always wins and nothing links against Nix's libraries. Don't
  bring back a Nix profile on PATH or `LIBRARY_PATH` (nx 0.x's `nx add clang`
  replaced `/usr/bin/cc`, and Bevy then found no Vulkan driver; doc/product.md
  7.1). Compilers belong in `devlibs.toml`; `-devel` packages come from `nx
  add`, which matches them to the image's libraries.
- **PAM and the keyring**: `pam_oo7` unlocks the oo7 login keyring only with
  a typed password. authselect `with-fingerprint` puts `pam_fprintd` in
  `system-auth` as `sufficient` ahead of `pam_unix`, so any service that
  includes it can log in by finger and hand `pam_oo7` nothing; apps then
  report their secrets as missing. `/etc/pam.d/greetd` takes auth from
  `password-auth` for that reason; `30-desktop.sh` fails the build if it drifts.
- **nx lives in its own repo**: Siddhj2206/nx ships `nx-bootc` (Fedora's
  `nx-libs` claims the name `nx`) in the COPR `siddhj2206/nx`, installed from
  its section in `base.toml` at the pinned version, where its units are
  declared too. The RPM's scriptlets apply nx's presets, so a unit nx adds
  fails the enablement audit until the manifest names it. Change nx there and
  tag a release; Packit builds it and Renovate bumps the pin. COPR prunes a
  superseded build after about 14 days, so don't leave that bump open. A
  Fedora rebase needs nx built for the new Fedora: it links the image's
  libsolv and librpm.
- **fish vendor_conf.d order**: fish sources it in name order, and nx's
  tools reach PATH in nx's `nx.fish`. Our defaults are `zz-neptuno.fish`, so
  their `command -q` guards see them; a bats test pins the order.
- **Rebasing a machine from the Bluefin-era image** (the laptop, 2026-11-16):
  ostree's /etc merge keeps any file the old system modified, so the old
  image's state shadows ours. Found: `/etc/selinux` (a local semanage rule
  kept the old compiled policy and dropped dms-greeter's file contexts, so the
  greeter could not write its cache), an `fstab` line for `/` (composefs root
  cannot be remounted, so `systemd-remount-fs` fails), old unit files in
  `/etc/systemd/system` overriding image packages (asusd), and a stale
  `/etc/pam.d/dankshell`. Dynamic system uids also moved between the images,
  leaving `/var` files owned by the wrong account. A fresh `/etc` (ISO or
  bcvk) never shows any of this; check `ostree admin config-diff` after a
  rebase.
- **Triton is an image layer, not a package**: the Containerfile copies
  `ghcr.io/siddhj2206/triton` (Triton's CI publishes it on every commit to
  its master; Renovate bumps the digest at any time). Its niri files in
  `/etc/skel/.config/niri/triton/` are generated by `triton init --root /` in
  `30-desktop.sh`, never kept here: hand-kept copies are what went stale with
  DMS. The skel `config.kdl` is ours and must keep Triton's include lines
  (`triton/window-rules.kdl` and `triton/base.kdl` first, `triton/index.kdl`
  last); a bats test pins the order. A Triton change that needs a new runtime
  tool shows in `triton doctor`; name its package in `desktop.toml`.
- **Weak deps are off at build time** (`install_weak_deps=0`), so a
  Recommends that a package needs at runtime must be named in a manifest.
  Found: `nix-core` recommends busybox, its sandbox `/bin/sh`.
- **The initramfs is ours**: `50-initramfs.sh` rebuilds it, because the
  base's was generated before our removals and without
  `dracut.conf.d/90-neptuno.conf`. Anything that should change what boots
  (drivers, firmware, dracut modules) goes in that conf, not a removal alone.
- **Background jobs stay off the boot path**: a base unit wanted by
  `multi-user.target` that does maintenance (appstream, mandb) goes in
  `removals.toml`'s `disabled` list, and a low-priority timer replaces it if
  the work still matters. A daily job with `ConditionACPower=true` needs an
  hourly timer plus a last-success stamp (`flatpak-update`), or a day on
  battery skips a whole day. `flatpak update` with no refs already refreshes
  appstream. User units that notify are wanted by `graphical-session.target`,
  not `default.target`, and record "already told" only after `notify-send`
  succeeds.
- **Cleanup**: Fedora 45 keeps repo files in `/usr/share/dnf5/repos.d` as well
  as `/etc/yum.repos.d`; sweep both or COPRs ship enabled.

## Validation

`just lint check test-unit`, then `just build rechunk test-image` for
anything that changes the image. Contract tests that read a path take a
sandbox root (`CLEAN_ROOT`, `UNIT_ROOT`, a temporary `TEST_ROOT`): an assert
on an absolute host path passes on a Neptuno host and fails in CI. The
manifest contract is `tests/contract/manifests_test.bats`; overlay
promises (nx, fish order, PAM, env) are in `tests/contract/system-files_test.bats`.
