{
  description = "br: Brave built from source without Tor support";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/master";

  outputs =
    { self, nixpkgs }:
    let
      supportedSystems = [ "x86_64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
      overlay = final: _prev: {
        br = final.callPackage ./package.nix { };
      };
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
          };
        in
        {
          inherit (pkgs) br;
          default = pkgs.br;
          br-ccache = pkgs.br.override { persistentCompilerCache = true; };
          source-patch-preflight = pkgs.br.passthru.sourcePatchPreflight;
        }
      );

      overlays.default = overlay;

      nixosModules.default = import ./nix/module.nix { inherit self; };

      checks = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          package = self.packages.${system}.br;
          sourceMetadata = builtins.fromJSON (builtins.readFile ./nix/sources.json);
        in
        {
          source-policy =
            pkgs.runCommand "br-source-policy"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.jq
                ];
              }
              ''
                ${pkgs.bash}/bin/bash ${./scripts/verify.sh} --source ${self}
                touch "$out"
              '';

          package-evaluation = pkgs.runCommand "br-package-evaluation" { } ''
            test ${nixpkgs.lib.escapeShellArg package.pname} = br
            test ${nixpkgs.lib.escapeShellArg package.version} = \
              ${nixpkgs.lib.escapeShellArg sourceMetadata.version}
            test ${
              nixpkgs.lib.escapeShellArg (
                toString (
                  nixpkgs.lib.all (
                    patch:
                    !(nixpkgs.lib.hasInfix "revert-Show-Linux-first-run-terms-of-service-dialog-by-default.patch" (
                      toString patch
                    ))
                  ) package.unwrapped.patches
                )
              )
            } = 1
            touch "$out"
          '';

          core-dependencies = package.unwrapped.passthru.sources.coreNodeModules;
          web-discovery-dependencies = package.unwrapped.passthru.sources.wdpNodeModules;
          devtools-esbuild = package.unwrapped.passthru.sources.devtoolsEsbuild;
        }
        // nixpkgs.lib.optionalAttrs ((sourceMetadata.corePackageManager or "npm") == "npm") {
          leo-artifacts = package.unwrapped.passthru.sources.leoArtifacts;
        }
        // nixpkgs.lib.optionalAttrs ((sourceMetadata.corePackageManager or "npm") == "pnpm") {
          core-pnpm-cache = package.unwrapped.passthru.sources.corePnpmDeps;
        }
        // nixpkgs.lib.optionalAttrs ((sourceMetadata.wdpPackageManager or "npm") == "pnpm") {
          web-discovery-pnpm-cache = package.unwrapped.passthru.sources.wdpPnpmDeps;
        }
      );

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);
    };
}
