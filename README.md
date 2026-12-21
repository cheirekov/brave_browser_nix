# br

`br` is a Nix-packaged downstream build of Brave Browser compiled from
upstream source with Brave's Tor functionality disabled.

This project is unofficial, is not affiliated with or endorsed by Brave
Software, and is not an official Brave distribution. The neutral `BR` desktop
icon is used to avoid presenting the downstream package as an official build.
It is built in Brave's community/source mode because the private service keys
required by official builds are not distributed with the public source tree.

## Installation

Replace `OWNER` with the GitHub owner of your fork:

```console
nix profile install github:OWNER/br#br
```

Building locally requires substantial disk, memory, and time:

```console
nix build github:OWNER/br#br
```

Only `x86_64-linux` is currently exposed. Chromium and Brave have upstream
arm64 support, but this package does not claim it until the complete downstream
build has been verified there.

## NixOS flake usage

Add the input:

```nix
inputs.br.url = "github:OWNER/br";
```

Consume the package directly:

```nix
environment.systemPackages = [
  inputs.br.packages.${pkgs.system}.br
];
```

Or use the overlay:

```nix
nixpkgs.overlays = [ inputs.br.overlays.default ];
environment.systemPackages = [ pkgs.br ];
```

The optional module installs the package and configures its setuid sandbox:

```nix
imports = [ inputs.br.nixosModules.default ];
programs.br.enable = true;
```

The package and overlay do not depend on the module. Home Manager users can
install `inputs.br.packages.${pkgs.system}.br` in `home.packages`; the browser
can use unprivileged user namespaces when the NixOS setuid wrapper is absent.

## Design

```text
Upstream Brave
      │
      ▼
Pinned source
      │
      ▼
Nix build
      │
      ├── Tor disabled at compile time
      ├── minimal downstream naming
      └── isolated profile
      │
      ▼
     br
```

The exact Brave Stable and Chromium versions are recorded in
[`nix/sources.json`](nix/sources.json). `brave-core` and every unconditional
Linux dependency in its `DEPS` file are fixed-output sources with hashes in
[`nix/sources.json`](nix/sources.json). Chromium's much larger recursive source
graph is taken from the locked nixpkgs Chromium expression at exactly the same
Chromium version. nixpkgs assembles that graph from individually hashed Gitiles
sources; no `gclient` download or other network access occurs in the browser
build.

The metadata records Brave core's dependency manager. Releases through the
1.93 line use the root `package-lock.json`; their dependencies and separate
`@brave/leo` build remain compatible with the existing fixed-output npm path.
Newer releases use `pnpm-lock.yaml`. They are fetched with pnpm 11,
`fetchPnpmDeps`, and fetcher version 4, then installed offline with scripts
disabled. The browser derivation runs only the lifecycle scripts authorized by
upstream `allowBuilds`, so the workspace owns the `@brave/leo` preparation.
The Chromium/Brave compilation consumes the resulting immutable node tree
offline in both cases.

Web Discovery uses its own pinned dependency graph. Its legacy npm lockfile
uses the original fixed-output derivation. New releases use a separate
fixed-output pnpm store, then install from that store offline. The browser
build copies the resulting dependency and workspace trees into the source.

Brave currently declares `enable_tor` in
`components/tor/buildflags/buildflags.gni`. Its buildflag target maps that GN
argument to `BUILDFLAG(ENABLE_TOR)`, which guards the Tor services, commands,
and UI call sites. The package passes `enable_tor=false` to GN. No policy,
runtime preference, or binary removal is used to disable Tor.

The executable and desktop file are named `br`. Most source-level Brave branding is
left intact to minimize trademark and maintenance risk. The wrapper always
passes `--user-data-dir="${XDG_CONFIG_HOME:-$HOME/.config}/br"`, so it does not
share upstream Brave's Linux profile at
`${XDG_CONFIG_HOME:-$HOME/.config}/BraveSoftware/Brave-Browser`.
A small downstream patch changes the compiled Linux default to the same `br`
path, preventing subsystems which bypass the command-line override from
recreating the upstream directory. Chromium consequently maps the cache to
`${XDG_CACHE_HOME:-$HOME/.cache}/br`.

All downstream modifications are described in this README and
[`patches/README.md`](patches/README.md): the GN argument, output packaging,
neutral icon, executable/desktop naming, and profile-selecting wrapper.

## Graphics runtime

The `br` wrapper includes Mesa in its runtime closure. On NixOS it selects
`/run/opengl-driver`; on other Linux distributions it uses the packaged Mesa
runtime. It exports the matching GLX/EGL, DRI, VA-API, and Vulkan search paths
without adding experimental Chromium flags. The existing X11/Wayland choice
and the profile at `~/.config/br` are unchanged.

## Brave services and extensions

The Nix cache signature establishes package provenance. Brave-hosted Sync uses
a separate `BraveServiceKey` request header as well as a token derived from the
Sync chain. Public source builds leave the service key empty, so an enabled
Sync setup and a local token do not guarantee that the hosted service accepts
the client. Do not put a private service key in a Nix expression or CI build
argument that can be copied into a public store or cache.

`br` uses Chromium's default Google Web Store endpoint for installing and
updating public extensions. Brave's component updater uses its own endpoint.
The stock Brave Web Store routing requires a service key and returned HTTP 403
for this public source build. Chromium's Web Store CRX publisher proof and
extension policies apply to the direct Google route.

To validate a new build, use a temporary profile with no managed or unpacked
copy of the extension. Install the public Bitwarden extension from the Chrome
Web Store, confirm its ID and source in `brave://extensions`, then restart the
browser and check that it stays enabled. Trigger an update check in the
extensions page and verify the Google updater response for that extension. A
successful `noupdate` response confirms the update check. Confirm an actual
version change separately when the store has a newer release.
If installation fails, record the browser version, installer error, applicable
extension policies from `brave://policy`, and HTTP status from the extension
updater. Keep cookies, credentials, and full network logs out of public issues.

For hosted Sync, use `brave://sync-internals` to check the server URL, HTTP
status, and whether a sync cycle completed. A generated chain token and an
HTTP 403 point to a service authorization failure. Confirm whether Brave
supports access for downstream builds before changing authentication.
[Brave build configuration](https://github.com/brave/brave-browser/wiki/Build-configuration)
documents the service settings separately from package signing.

[Brave's `go-sync` server](https://github.com/brave/go-sync) is an option for a
separate test chain. Brave documents a custom Sync URL for
[desktop and Android](https://github.com/brave/brave-browser/issues/43181).
Check support on the target mobile release first, especially on
[iOS](https://github.com/brave/brave-browser/issues/48659). Before moving any
existing data, confirm two-way sync using a disposable bookmark and the same
server URL on both clients. Keep the existing chain intact during that test.

On non-NixOS systems with the proprietary NVIDIA driver, launch `br` through a
system driver wrapper such as NixGL so the userspace libraries match the loaded
kernel driver. That configuration is outside the packaged Mesa fallback.

## Updating

Check the official Linux Stable channel without changing files:

```console
./scripts/update.sh --check
```

Apply an update locally:

```console
./scripts/update.sh
```

The updater reads Brave's official Linux x64 Stable channel endpoint (not
GitHub's ambiguous `latest` release). It rejects beta, nightly, arbitrary
`--version` values, and downgrades. It fetches the tagged core, regenerates all
Brave DEPS hashes and dependency metadata, updates the nixpkgs lock, verifies
an exact Chromium version match, and runs the lightweight checks. If nixpkgs
has not yet packaged Brave's Chromium revision, the updater exits with the
temporary status `75` and restores both metadata files. The scheduled workflow
treats only this status as a successful deferred update, records the reason in
its job summary, and publishes no PR. Unsupported source formats, hash failures,
and test failures remain errors. The sole Chromium exception is the verified
`159.0.8154.58` to `159.0.8154.59` upstream patch, which changes only
`chrome/VERSION` and retains exactly the same dependency revisions. Once
nixpkgs supplies `.59` directly the patch is skipped. Scheduled automation
tracks the Stable channel.

The scheduled GitHub workflow opens or updates an idempotent
`automation/brave-VERSION` pull request. Before updating an existing branch it
requires one unmerged automation commit, the GitHub Actions bot identity, the
expected commit subject, and changes confined to `flake.lock` and
`nix/sources.json`. Updates use an exact remote SHA lease; a foreign edit or
race fails closed. A closed PR is not silently replaced with a duplicate. The
workflow never merges and never starts the full browser build. After publishing
a new PR, it closes an older Stable PR only when the bot identity, expected
subject, one-commit ancestry, and metadata-only file list are all proven. It
retains the old remote branch.

The updater uses the ephemeral repository `GITHUB_TOKEN` with only
`contents: write` and `pull-requests: write`. Repository Settings → Actions →
General must enable [“Allow GitHub Actions to create and approve pull
requests”][actions-settings] for PR creation. The repository-wide switch also
makes approval available to any trusted workflow that explicitly requests
`pull-requests: write`; this repository's updater never requests or performs
approval. Keeping the default workflow permission at read and granting writes
only in the updater limits the effective capability. A dedicated GitHub App is
warranted instead if separate PR-triggered workflows must run automatically
from bot-created events, but it adds a private key and token-minting lifecycle.

GitHub [suppresses most new workflow runs][token-events] caused by
`GITHUB_TOKEN`; supported pull-request events may instead wait for a maintainer
to approve the workflow run. The updater therefore runs `nix flake check`,
source verification, and the automation tests itself before publishing the PR.
The PR records that result; it does not claim a full browser build.

[actions-settings]: https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository#configuring-the-default-github_token-permissions
[token-events]: https://docs.github.com/en/actions/how-tos/writing-workflows/choosing-when-your-workflow-runs/triggering-a-workflow#triggering-a-workflow-from-a-workflow

## Verification

Lightweight evaluation and source-policy checks:

```console
nix flake check
./scripts/verify.sh --source .
```

Before a full build, the pinned Chromium patch set and Brave source patches
can be applied to the exact locked source snapshot without running GN or
compiling:

```console
nix build .#source-patch-preflight
```

This opt-in preflight is intentionally separate from the scheduled metadata
updater and lightweight checks because preparing and patching Chromium source
adds substantial download and disk costs.

Full verification after the resource-intensive build:

```console
nix build .#br
./scripts/verify.sh ./result
```

Workers with a private persistent cache mounted at `/compiler-cache` can select
`br-ccache`. This target applies the Chromium source redirects before passing
the compiler command to ccache. It has a separate Nix output path and checks
for a writable cache before configuring the browser.

The full verifier checks `/bin/br`, `--version`, the desktop entry, runtime
resource links, the isolated-profile wrapper, and the installed `args.gn`.
It requires `enable_tor=false`, release mode, and both `dcheck_always_on` and
`enable_expensive_dchecks` disabled. Chromium enables these diagnostic
assertions by default in community builds, where they can abort the browser.
The manual `full Brave build` workflow submits the selected
commit to the AWS orchestrator using the large memory-heavy worker profile.
GitHub Actions completes after submission. The commit receives a separate
`Nix AWS / br / x86_64-linux / large / memory-heavy` Check when AWS finishes.
Configure the protected environment using the infrastructure project's
[GitHub CI setup](https://github.com/cheirekov/nix-aws-build-infra/blob/ead40e563f321e343600ec9d3aacda7c8a6cf5ac/docs/github-ci.md).

For the recommended release gate:

1. Review the Stable update PR and copy its head ref, exact 40-character head
   commit SHA, and Brave version from `nix/sources.json`.
2. Open Actions → `full Brave build`, select the same ref in “Use workflow
   from”, and enter that ref, Brave version, and commit SHA in the three
   confirmation inputs.
3. Confirm that the run title and `Confirmed full-build selection` summary show
   the intended ref, commit, Stable channel, and version. A mismatch stops
   before provisioning the large builder.
4. Merge after the Nix AWS Check succeeds on that exact commit. The Check
   covers the build, result verification and cache publication. If the PR head
   changes, dispatch a new build for the new SHA.

### Graphical smoke test and profile acceptance

Run the staged executable from the target desktop before installing it:

```console
python3 scripts/smoke_browser.py ./result
```

The script uses a disposable home and XDG directories. It opens no remote
pages and uses a private DevTools pipe. It tests the browser-reported Linux
sandbox, reads known canvas and image colors from a compositor screenshot,
follows a local link, and reports the GL renderer and GPU compositor status.
For hardware acceptance, run it on the target display session and check the
renderer and compositing status against the expected hardware. A virtual
display or software renderer covers basic rendering. Run on X11 and Wayland
separately where both matter.

For the reported tab crashes, run a separate test on the target machine with
hardware acceleration enabled. Open and close an image and a video in Telegram
Web, navigate and play media on Facebook, and open and use ChatGPT. Repeat after
a clean restart. Record the browser version and whether any tab crashes, the
browser exits, or Crashpad records a new fatal report. Use the same actions on
the previous release when comparing results.

On Ubuntu, a sandbox startup failure can involve AppArmor's restrictions on
unprivileged user namespaces or a setuid helper that cannot elevate in the
current session. Correlate a fresh failure with kernel AppArmor events and
check the configured helper's owner, mode, mount flags, and launch context.
Keep the browser sandbox and host restrictions enabled. [Ubuntu AppArmor
documentation][ubuntu-apparmor] describes the namespace policy.

For an existing profile, fully quit the original browser and record its data
root and profile directory from `brave://version`. The display name shown in
the profile menu can differ from the directory name. Save the complete user
data root, including `Local State`, in a private backup. Make a separate
working copy under a fresh private XDG configuration root named `config/br`;
use a separate XDG cache root as well. Launch the staged executable on that
copy from the same desktop account with `--disable-sync` while checking local
migration. Verify the copied profile path before opening existing data. Verify
profile selection, bookmarks, history, local extension state and persistence
across a clean restart. Check keyring-backed data separately and use an
independent test profile for live Sync acceptance. If a rollback is needed,
close the candidate and use the previous executable with the original profile
or a fresh copy of the pre-upgrade backup. A profile opened by a newer Chromium
may have a newer schema.

[ubuntu-apparmor]: https://documentation.ubuntu.com/release-notes/24.04/#unprivileged-user-namespace-restrictions

## Licensing

The packaging and automation in this repository are MIT licensed. Brave core
is MPL-2.0 and Chromium plus third-party dependencies retain their own licenses
and notices. The build preserves upstream source notices and generated
third-party licensing resources. See [`LICENSES/UPSTREAM.md`](LICENSES/UPSTREAM.md).
