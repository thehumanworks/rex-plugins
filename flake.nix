{
  description = "Plugins for Rex, the terminal multiplexer";

  inputs.nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0";

  outputs =
    { self, ... }@inputs:
    let
      inherit (inputs.nixpkgs) lib;

      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      forEachSupportedSystem =
        f:
        lib.genAttrs supportedSystems (
          system:
          f {
            inherit system;
            pkgs = import inputs.nixpkgs {
              inherit system;
              config.allowUnfree = true;
            };
          }
        );
    in
    {
      # nix run github:thehumanworks/rex-plugins -- PLUGIN...
      packages = forEachSupportedSystem (
        { pkgs, ... }:
        {
          default = pkgs.writeShellScriptBin "rex-plugins" ''
            exec ${pkgs.runtimeShell} ${self}/install.sh "$@"
          '';
        }
      );

      checks = forEachSupportedSystem (
        { pkgs, ... }:
        {
          agents =
            pkgs.runCommand "agents-tests"
              {
                nativeBuildInputs = [
                  pkgs.lua
                  pkgs.python3
                ];
              }
              ''
                cd ${self}
                for test in tests/*.lua; do
                  lua "$test"
                done
                python3 -I tests/permission.py
                touch "$out"
              '';
        }
      );

      devShells = forEachSupportedSystem (
        { pkgs, system }:
        {
          default = pkgs.mkShellNoCC {
            packages = [
              self.formatter.${system}
              pkgs.git
              pkgs.gh
              pkgs.micro
              pkgs.lua
              pkgs.python3
              pkgs.bash
            ];
          };
        }
      );

      formatter = forEachSupportedSystem ({ pkgs, ... }: pkgs.nixfmt);
    };
}
