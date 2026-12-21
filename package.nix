{
  lib,
  pkgs,
  stdenv,
  chromium,
  makeWrapper,
  copyDesktopItems,
  makeDesktopItem,
  libva,
  pipewire,
  wayland,
  gtk3,
  gtk4,
  libkrb5,
  mesa,
  xdg-utils,
  persistentCompilerCache ? false,
}:
let
  sources = import ./nix/source.nix { inherit pkgs; };
  chromiumSource = import ./nix/chromium-source.nix {
    available = chromium.version;
    required = sources.chromiumVersion;
    revision = chromium.passthru.upstream-info.DEPS.src.rev or null;
  };
  nixpkgsProvidesBuildTools = lib.versionAtLeast chromiumSource.version "154";
  braveVersionParts = lib.splitString "." sources.version;
  braveGnImports = lib.concatStringsSep " " [
    ''import("//brave/build/args/brave_defaults.gni")''
    ''import("//brave/build/args/blink_platform_defaults.gni")''
    ''import("//brave/build/args/branding_defaults.gni")''
    ''import("//brave/build/args/desktop_defaults.gni")''
  ];
  redirectCC = pkgs.writeShellScript "brave-redirect-cc" (builtins.readFile ./nix/redirect-cc.sh);
  cachedCC = pkgs.writeShellScript "brave-cache-cc" ''
    set -eu
    compiler=$(command -v -- "$1")
    shift
    export CCACHE_NAMESPACE="$compiler"
    exec ${pkgs.ccache}/bin/ccache "$compiler" "$@"
  '';
  # Apply the source override before ccache sees the compiler arguments.
  redirectCachedCC = pkgs.writeShellScript "brave-redirect-cache-cc" ''
    exec ${redirectCC} ${cachedCC} "$@"
  '';
  compilerCacheSetup = ''
    if [ ! -w /compiler-cache ]; then
      echo 'br-ccache requires a writable persistent /compiler-cache mount' >&2
      exit 1
    fi
    read -r cache_block_size cache_blocks < <(stat -f -c '%S %b' /compiler-cache)
    export CCACHE_CONFIGPATH=/dev/null CCACHE_DIR=/compiler-cache CCACHE_COMPILERCHECK=content
    export CCACHE_BASEDIR="$NIX_BUILD_TOP" CCACHE_MAXSIZE="$((cache_block_size * cache_blocks * 8 / 10 / 1048576))MiB"
    export CCACHE_TEMPDIR="$TMPDIR/br-ccache-tmp" CCACHE_UMASK=002
  '';

  chromiumPatches = base:
    builtins.filter (
      patch:
      !(lib.hasInfix "revert-Show-Linux-first-run-terms-of-service-dialog-by-default.patch" (
        toString patch
      ))
    ) (base.patches or [ ])
    ++ lib.optional (chromiumSource.patch != null) chromiumSource.patch;

  sourceUnpack =
    lib.concatMapStrings (
      { path, url, hash }:
      let
        source = pkgs.fetchurl { inherit url hash; };
      in
      ''
        if [ ! -e "src/${path}" ]; then
          install -Dm644 ${source} "src/${path}"
        fi
      ''
    ) chromiumSource.testFiles
    + ''
      cp -a ${sources.core} src/brave
      chmod -R u+w src/brave
    ''
    + lib.concatStringsSep "\n" (
      lib.mapAttrsToList (path: source: ''
        mkdir -p "src/brave/${lib.dirOf path}"
        cp -a ${source} "src/brave/${path}"
        chmod -R u+w "src/brave/${path}"
      '') sources.deps
    )
    + ''
      mkdir -p src/brave/vendor/web-discovery-project/.git
      printf '%s\n' '${sources.deps."vendor/web-discovery-project"}' \
        > src/brave/vendor/web-discovery-project/.git/HEAD
    '';

  sourcePatch = ''
    bash ${./scripts/apply-upstream-patches.sh} ${./patches/0000-fix-brave-patch-walker.patch}
    if grep -Fq 'BraveGetDefaultUserDataDirectory' brave/chromium_src/chrome/common/chrome_paths_linux.cc; then
      patch --batch --forward -p1 < ${./patches/0003-modern-user-data-directory.patch}
    else
      patch --batch --forward -p1 < ${./patches/0001-use-br-user-data-directory.patch}
    fi
    patch --batch --forward --fuzz=0 -p1 < ${./patches/0004-use-chromium-webstore-updates.patch}
  '';

  unwrappedBase = chromium.passthru.mkDerivation (base: {
    name = "br-browser";
    version = sources.version;
    packageName = "br";
    # Brave carries the same Linux EULA default change in its own patch set.
    # Applying nixpkgs' Chromium backport first makes Brave's patch driver
    # correctly reject the duplicate as already applied.
    patches = chromiumPatches base;
    buildTargets = [
      "chrome_sandbox"
      "brave"
    ];
    outputs = [
      "out"
      "sandbox"
    ];
    postUnpack = (base.postUnpack or "") + sourceUnpack;

    postPatch = ''
      export HOME="$TMPDIR/br-home"
      mkdir -p "$HOME"
      cp -a ${sources.coreNodeModules}/node_modules brave/
      chmod -R u+w brave/node_modules
      ${
        if sources.corePackageManager == "pnpm" then
          ''
            (
              cd brave
              patchShebangs node_modules
              pnpm_config_offline=true pnpm rebuild
              patchShebangs node_modules
            )
          ''
        else
          ''
            mkdir -p "$TMPDIR/br-npm-cache"
            (
              cd brave
              patchShebangs node_modules
              npm_config_cache="$TMPDIR/br-npm-cache" \
                npm rebuild --offline --no-audit --no-fund
              patchShebangs node_modules
            )
            # npm-era releases use a Git dependency whose prepare artifacts
            # are built from a separately pinned dependency graph.
            rm -rf brave/node_modules/@brave/leo
            cp -a ${sources.leoArtifacts} brave/node_modules/@brave/leo
            chmod -R u+w brave/node_modules/@brave/leo
          ''
      }
      mkdir -p brave/vendor/web-discovery-project/node_modules
      cp -a ${sources.wdpNodeModules}/node_modules/. \
        brave/vendor/web-discovery-project/node_modules/
      rm -rf brave/vendor/web-discovery-project/modules
      cp -a ${sources.wdpNodeModules}/modules \
        brave/vendor/web-discovery-project/modules
      chmod -R u+w \
        brave/vendor/web-discovery-project/node_modules \
        brave/vendor/web-discovery-project/modules

      ${lib.optionalString ((sources.wdpPackageManager or "npm") == "pnpm") ''
        # This action uses Nix's pnpm and the workspace prepared above from
        # the lockfile. Prevent pnpm from downloading or reinstalling either.
        substituteInPlace brave/script/web_discovery_project.py \
          --replace-fail "[pnpm, 'run', 'build-module']" \
            "[pnpm, '--config.pm-on-fail=ignore', '--config.verify-deps-before-run=false', 'run', 'build-module']"
      ''}

      ${sourcePatch}
      substituteInPlace chrome/installer/linux/BUILD.gn \
        --replace-fail 'import("//build/config/sysroot.gni")' 'import("//build/config/sysroot.gni")

      installer_sysroot = sysroot
      if (installer_sysroot == "") {
        installer_sysroot = "/"
      }' \
        --replace-fail 'rebase_path(sysroot, root_build_dir)' 'rebase_path(installer_sysroot, root_build_dir)'
      if grep -Fq '"CARGO=abs@"' brave/components/common/rust_to_wasm.gni; then
        substituteInPlace brave/components/common/rust_to_wasm.gni \
          --replace-fail '    response_file_contents = [' '    response_file_contents = [
        "CARGO_HOME=abs@" +
            rebase_path("//brave/third_party/wasm/cargo-home", root_build_dir),'
      else
        substituteInPlace brave/components/common/rust_to_wasm.gni \
          --replace-fail \
            '    response_file_contents = [ "PATH=./" + host_path_sep +' \
            '    response_file_contents = [
      "CARGO_HOME=" +
          rebase_path("//brave/third_party/wasm/cargo-home"),
      "PATH=./" + host_path_sep +'
      fi

      # The upstream build command copies Brave's branding files into their
      # Chromium destinations immediately before GN generation.
      node --input-type=module <<'EOF'
      import config, * as configModule from './brave/build/commands/lib/config.ts'
      import branding from './brave/build/commands/lib/branding.js'
      if (configModule.setConfigInstance) {
        configModule.setConfigInstance(configModule.Config.load())
      }
      config.channel = ""
      branding.update()
      EOF

      cp chrome/VERSION chrome/VERSION.chromium
      sed -i \
        -e 's/^MINOR=.*/MINOR=${builtins.elemAt braveVersionParts 0}/' \
        -e 's/^BUILD=.*/BUILD=${builtins.elemAt braveVersionParts 1}/' \
        -e 's/^PATCH=.*/PATCH=${builtins.elemAt braveVersionParts 2}/' \
        chrome/VERSION

      # nixpkgs' Chromium postPatch normalizes every executable file and then
      # runs patchShebangs over the complete tree. Keep Cargo's immutable
      # vendored sources out of that pass: changing even an unused test script
      # invalidates its .cargo-checksum.json, while touching an executable WASM
      # fixture can corrupt it.
      mv brave/tools/crates/vendor "$TMPDIR/brave-tools-crates-vendor"
      mv brave/third_party/wasm/vendor "$TMPDIR/brave-wasm-vendor"
    ''
    + base.postPatch
    + ''
      mv "$TMPDIR/brave-tools-crates-vendor" brave/tools/crates/vendor
      mv "$TMPDIR/brave-wasm-vendor" brave/third_party/wasm/vendor

      # wasm-pack runs cargo metadata before forwarding its explicit Cargo
      # arguments. Give that subprocess a dedicated Cargo home whose source
      # replacement is independent of Ninja's working directory.
      mkdir -p brave/third_party/wasm/cargo-home
      cat > brave/third_party/wasm/cargo-home/config.toml <<EOF
      [source.crates-io]
      replace-with = "vendored-sources"

      [source.vendored-sources]
      directory = "$(pwd)/brave/third_party/wasm/vendor"

      [net]
      offline = true
      EOF

    ''
    + lib.optionalString (!nixpkgsProvidesBuildTools) ''
      # Brave builds additional Rust/WASM tools which need Cargo alongside the
      # rustc link already installed by nixpkgs' Chromium postPatch.
      ln -s ${pkgs.buildPackages.cargo}/bin/cargo \
        third_party/rust-toolchain/bin/cargo
      # DevTools requires its exact platform-specific esbuild binary at a CIPD
      # path. The generic npm graph omits this optional platform package.
      mkdir -p third_party/devtools-frontend/src/third_party/esbuild
      ln -s ${sources.devtoolsEsbuild}/bin/esbuild \
        third_party/devtools-frontend/src/third_party/esbuild/esbuild
    ''
    + ''
      python3 brave/build/util/version.py gen chrome/VERSION
    '';

    # Brave's command wrapper normally supplies these source-tree Python
    # paths. Ninja actions patched by Brave import brave_chromium_utils and
    # must inherit the same environment when built through nixpkgs Chromium.
    preBuild = (base.preBuild or "") + ''
      # depot_tools/utils.py shadows SPIRV-Tools' utils namespace package.
      export PYTHONPATH="$(pwd)/brave/script:$(pwd)/tools/grit/grit/extern:$(pwd)/brave/vendor/requests:$(pwd)/brave/third_party/cryptography:$(pwd)/brave/third_party/macholib:$(pwd)/build''${PYTHONPATH:+:$PYTHONPATH}"
      export PYTHONUNBUFFERED=1
      export CARGO_NET_OFFLINE=true
    '';

    nativeBuildInputs =
      (base.nativeBuildInputs or [ ])
      ++ [ pkgs.gitMinimal ]
      ++ lib.optionals (sources.corePackageManager == "pnpm") [
        sources.braveNode
        sources.bravePnpm
      ];

    gnFlags = {
      # This upstream GN argument generates BUILDFLAG(ENABLE_TOR).
      enable_tor = false;
      brave_channel = "";
      # Official Brave builds require private service keys which are not part
      # of the public source tree. Build the supported community/source variant.
      is_official_build = false;
      # Chromium otherwise derives both of these as true from a non-official
      # build. Keep the community build in release/static mode: component debug
      # libraries do not carry the final Rust allocator dependency closure.
      is_debug = false;
      # Chromium enables diagnostic DCHECKs by default in community builds.
      # Match release behavior for these assertions in the browser package.
      dcheck_always_on = false;
      enable_expensive_dchecks = false;
      is_component_build = false;
      # Chromium defaults community Linux builds to its downloaded CIPD mold.
      # Nixpkgs already supplies lld through the system LLVM toolchain.
      use_mold = false;
      # Brave normally redirects Chromium compilation units through Siso so
      # matching brave/chromium_src wrappers are compiled instead. Nixpkgs
      # builds with Ninja, so provide the equivalent compiler wrapper.
      cc_wrapper = "${if persistentCompilerCache then redirectCachedCC else redirectCC}";
    };

    installPhase = ''
      runHook preInstall
      libExecPath="$out/libexec/br"
      mkdir -p "$libExecPath" "$sandbox/bin"
      cp -v "$buildPath/"*.so "$buildPath/"*.pak "$buildPath/"*.bin "$libExecPath/"
      cp -v "$buildPath/libvulkan.so.1" "$buildPath/vk_swiftshader_icd.json" "$libExecPath/"
      cp -v "$buildPath/icudtl.dat" "$buildPath/chrome_crashpad_handler" "$libExecPath/"
      cp -vLR "$buildPath/locales" "$buildPath/resources" "$libExecPath/"
      cp -v "$buildPath/brave" "$libExecPath/br"
      if [ -d "$buildPath/swiftshader" ] \
        && find "$buildPath/swiftshader" -maxdepth 1 -name '*.so' -print -quit | grep -q .; then
        mkdir -p "$libExecPath/swiftshader"
        cp -v "$buildPath/swiftshader/"*.so "$libExecPath/swiftshader/"
      fi
      cp -v "$buildPath/chrome_sandbox" "$sandbox/bin/br-sandbox"
      mkdir -p "$out/share/br"
      cp -v "$buildPath/args.gn" "$out/share/br/build-args.gn"
      runHook postInstall
    '';

    passthru = {
      inherit sources;
      sandboxExecutableName = "br-sandbox";
    };
    requiredSystemFeatures = [ "big-parallel" ];
    meta = {
      description = "Downstream Brave build compiled without Tor support";
      homepage = "https://github.com/brave/brave-core";
      license = lib.licenses.mpl20;
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.fromSource ];
    };
  });

  # Brave's own build command imports these defaults before adding individual
  # GN arguments. chromium.passthru.mkDerivation accepts only key/value flags,
  # so prepend the imports to the generated --args string afterwards.
  unwrapped = unwrappedBase.overrideAttrs (
    old:
    {
      configurePhase =
        lib.optionalString persistentCompilerCache compilerCacheSetup
        + builtins.replaceStrings [ "gn gen --args='" ] [ "gn gen --args='${braveGnImports} " ] old.configurePhase;
    }
    // lib.optionalAttrs persistentCompilerCache {
      postBuild = (old.postBuild or "") + ''
        ${pkgs.ccache}/bin/ccache --show-stats
      '';
    }
  );

  sourcePatchPreflight = pkgs.stdenvNoCC.mkDerivation {
    pname = "br-source-patch-preflight";
    version = sources.version;
    unpackPhase = unwrappedBase.unpackPhase;
    inherit (unwrappedBase) postUnpack;
    patches = unwrappedBase.patches;
    nativeBuildInputs = [
      pkgs.gitMinimal
      pkgs.python3
    ];
    # Keep the Brave patch driver explicit here. Its source-root assumption is
    # tied to the Chromium derivation's unpack phase, so run it immediately
    # after stdenv has completed the pinned Chromium patchPhase.
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = ''
      runHook preInstall
      ${sourcePatch}
      touch "$out"
      runHook postInstall
    '';
    meta = {
      description = "Apply pinned Chromium and Brave source patches without compiling";
      platforms = [ "x86_64-linux" ];
    };
  };

  libPath = lib.makeLibraryPath [
    libva
    pipewire
    wayland
    gtk3
    gtk4
    libkrb5
  ];
  desktopItem = makeDesktopItem {
    name = "br";
    desktopName = "BR";
    genericName = "Web Browser";
    comment = "Browse the Web";
    exec = "br %U";
    icon = "br";
    terminal = false;
    startupNotify = true;
    startupWMClass = "Brave-browser";
    categories = [
      "Network"
      "WebBrowser"
    ];
    mimeTypes = [
      "text/html"
      "application/xhtml+xml"
      "x-scheme-handler/http"
      "x-scheme-handler/https"
    ];
  };
in
assert lib.assertMsg (
  chromiumSource.version == sources.chromiumVersion
) "br requires Chromium ${sources.chromiumVersion}; nixpkgs supplies ${chromium.version}";
stdenv.mkDerivation ({
  pname = "br";
  inherit (sources) version;
  dontUnpack = true;
  nativeBuildInputs = [
    makeWrapper
    copyDesktopItems
  ];
  desktopItems = [ desktopItem ];
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/share/icons/hicolor/scalable/apps" "$out/share/br"
    install -m755 ${./nix/br-wrapper.sh} "$out/bin/br"
    substituteInPlace "$out/bin/br" \
      --replace-fail '@browser@' '${unwrapped}/libexec/br/br' \
      --replace-fail '@sandbox@' '${unwrapped.sandbox}/bin/br-sandbox' \
      --replace-fail '@libPath@' '${libPath}' \
      --replace-fail '@mesa@' '${mesa}' \
      --replace-fail '@xdgUtils@' '${xdg-utils}/bin'
    install -m644 ${./assets/br.svg} "$out/share/icons/hicolor/scalable/apps/br.svg"
    ln -s ${unwrapped}/share/br/build-args.gn "$out/share/br/build-args.gn"
    runHook postInstall
  '';
  passthru = {
    inherit unwrapped;
    inherit sourcePatchPreflight;
    inherit (unwrapped) sandbox;
    inherit (unwrapped.passthru) sandboxExecutableName sources;
  };
  meta = unwrapped.meta // {
    mainProgram = "br";
  };
} // lib.optionalAttrs persistentCompilerCache {
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME="$(mktemp -d)"
    ${pkgs.bash}/bin/bash ${./scripts/verify.sh} "$out"
    runHook postInstallCheck
  '';
})
