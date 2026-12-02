# The floor system (Ubuntu 24.04) for `floor-check.sh`

The AppImage must run on glibc 2.39 systems. `../floor-check.sh` proves it by
running every release build on an unpacked **Ubuntu 24.04** system, the "floor".
This folder holds the recipe for that system; the system itself (about 430 MB)
lives outside the repository and is never committed.

## Make it

```sh
qt/packaging/floor/make-floor.sh DEST            # online: downloads ~30 MB image + packages
qt/packaging/floor/make-floor.sh DEST DEB_DIR    # offline, from kept .deb files
```

- Creates `DEST/rootfs` from the official **Ubuntu Base 24.04.5** image
  (`ubuntu-base-24.04.5-base-amd64.tar.gz`, SHA-256 pinned in the script). It
  uses `DEST/ubuntu-base-24.04.5-base-amd64.tar.gz` if that file is there and
  downloads it otherwise.
- Adds the packages in [`packages.txt`](packages.txt), `--no-install-recommends`:
  the libraries the AppImage expects from the user's system (GLib, PulseAudio
  client, fontconfig, X11/xcb, OpenGL) and, for the launch test, a virtual
  display (`xvfb`) and `xwininfo`.
- Runs rootless: bubblewrap provides a fake root. Two packages that need real
  root to set up (`man-db`, and `x11-apps`, which pulls it in) are left out; the
  check does not use them.
- Deletes apt's package lists and index caches afterwards (re-downloadable). The
  downloaded `.deb` files stay in `rootfs/var/cache/apt/archives`, so the next
  rebuild can run offline: pass that folder as `DEB_DIR` (copy it out first).
- Refuses to overwrite an existing `DEST/rootfs`.

**Limit: the floor carries 24.04's updates, not the original release.** Both the
existing floor and the online path install the newest 24.04 update of each
package (for example GLib `2.80.0-6ubuntu3.10`, libstdc++ `14.2.0-4ubuntu2~24.04.1`).
A bundled file that needs something only an update added would pass here and
fail on a 24.04 or Mint 22 system that has not installed its updates. The glibc
and C++ runtime version ceilings (`check-glibc-ceiling.sh`) do not depend on the
floor and still hold. Stable-release updates rarely add functions, but this is
a gap, not a guarantee. The check prints the GLib, PulseAudio and C++ runtime
versions it ran against, so every release log records them.

Verified 2026-12-02: an offline rebuild from the kept `.deb` files gave the same
201 fully installed packages and versions as the original floor (compare
`dpkg-query -W -f '${db:Status-Abbrev} ${Package} ${Version}\n'` run inside
each), and the release candidate passed the full check on both. (The original
floor also has `x11-apps` unpacked but not configured; the recipe skips it.)

## Use it

```sh
OBSBOT_FLOOR_ROOT=DEST/rootfs qt/packaging/build-appimage.sh             # release build
qt/packaging/floor-check.sh DEST/rootfs 2.39 OBSBOT4Linux-x86_64.AppImage  # any AppImage
OBSBOT_FLOOR_ROOT=DEST/rootfs ctest --test-dir qt/build -R floor          # the check's own tests
```

The check never writes to the floor (it is mounted read-only), so one floor
serves every release. Needs `bwrap` (bubblewrap) on the build machine.
