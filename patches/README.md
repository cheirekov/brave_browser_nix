# Downstream patches

`0000-fix-brave-patch-walker.patch` repairs the Brave 1.93 legacy patch
driver. Its two `os.walk()` loops unpack only two values, although Python
returns `(root, directories, files)`. The compatibility patch also replaces
the obsolete `python-patch` backend, which requires exact hunk line numbers,
with GNU `patch`. Brave's current patch set contains valid unified diffs with
small upstream offsets, which GNU `patch` handles in the same way as the
current Brave Git-based tooling. For newer releases,
`scripts/apply-upstream-patches.sh` reads Brave's `patches/.repositories.cfg`
and applies each listed repository's patches from the pinned source snapshot.
The source snapshot needs no Git index or working-tree reset.

Brave's version updater normally reads the pristine Chromium `chrome/VERSION`
from Git metadata. Nix source snapshots deliberately contain no `.git`
directory, so the package creates the required `.chromium` sidecar from the
pristine file and writes the pinned Brave version fields directly before
running Brave's normal version generator.

`0001-use-br-user-data-directory.patch` changes Brave's Linux default user-data
directory from `BraveSoftware/Brave-Browser` to `br`. The wrapper also passes
the same directory explicitly. Patching the default is still necessary because
some Chromium paths, notably crash reporting, intentionally consult the default
instead of `--user-data-dir`. The patch therefore prevents a second
`BraveSoftware` directory from appearing next to the isolated `br` profile.
`0003-modern-user-data-directory.patch` preserves this profile location after
upstream reorganized its Linux profile code.

`0004-use-chromium-webstore-updates.patch` lets the Brave extensions client
inherit Chromium's Web Store URL handling for public extension installs and
updates. Its browser test checks that the Chromium Web Store and Brave
component updater endpoints are distinct. The package and source patch
preflight apply it to the pinned upstream tree.

`chromium-159.0.8154.59.patch` is the complete upstream `.58` → `.59`
diff (Chromium commit `feb46ee808abee961e9321277b70b55697d3f8ad`).
For this Chromium version, `nix/chromium-source.nix` also pins the two WebUI
test files that nixpkgs strips from Chromium and Brave's patches modify.
The build restores each file if the Chromium snapshot does not contain it.

Tor is disabled independently with Brave's supported `enable_tor=false` GN
argument. Apart from the compatibility fix needed to run Brave's patch driver,
Brave's own patch series remains unchanged and is applied before the downstream
profile and Web Store patches.

The runtime graphics fix does not require a source patch. The installed wrapper
uses `/run/opengl-driver` on NixOS and the packaged Mesa runtime elsewhere,
setting GLX/EGL, DRI, VA-API, and Vulkan discovery paths before starting `br`.
