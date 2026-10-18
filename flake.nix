{

  description = "NixOS Configuration by syoch";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs-2511.url = "github:nixos/nixpkgs/nixos-25.11";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager-2511 = {
      url = "github:nix-community/home-manager/release-25.11";
      inputs.nixpkgs.follows = "nixpkgs-2511";
    };
    astal.url = "github:aylur/astal";
    ags.url = "github:aylur/ags";

    nixos-generators.url = "github:nix-community/nixos-generators";
    nixos-generators.inputs.nixpkgs.follows = "nixpkgs";

    nix-on-droid = {
      url = "github:nix-community/nix-on-droid/release-24.05";
      inputs.nixpkgs.follows = "nixpkgs-2511";
      inputs.home-manager.follows = "home-manager-2511";
    };
  };

  inputs.sops-nix.url = "github:Mic92/sops-nix";
  inputs.sops-nix.inputs.nixpkgs.follows = "nixpkgs";

  inputs.syoch-infra.url = "github:syoch/infrastructure";

  # ocdesk: opencode model control plane (catalog + per-project policy) and the
  # free-fallback opencode plugin, consumed as a flake (packages + HM module).
  inputs.ocdesk.url = "github:syoch/ocdesk";

  inputs.vscode-server.url = "github:nix-community/nixos-vscode-server";

  outputs =
    {
      nixpkgs,
      nixpkgs-unstable,
      nixpkgs-2511,
      home-manager,
      home-manager-2511,
      sops-nix,
      ags,
      nixos-generators,
      nix-on-droid,
      syoch-infra,
      vscode-server,
      ...
    }@inputs:
    let
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        overlays = [
          (final: prev: {
            unstable = import nixpkgs-unstable {
              inherit (final) system;
            };

            # opencode 2.x side-by-side package (isolated from nixpkgs `opencode` 1.x).
            # Tests run inside a dockerTools image; nothing on the host is switched.
            opencode2 = final.callPackage ./packages/opencode2.nix { };

            # OpenChamber web UI for opencode (published @openchamber/web bundle,
            # dependency tree pinned by a committed package-lock.json).
            openchamber = final.callPackage ./packages/openchamber.nix { };

            # `verify` — repository check runner. Checks live in the repository
            # (`.agents/checks/<name>/run`); results go to
            # $XDG_DATA_HOME/opencode/verify. See packages/verify.nix.
            verify = final.callPackage ./packages/verify.nix { };

            # ocdesk's free-fallback plugin for OpenCode V2. The ocdesk HM module
            # still bundles the V1 plugin.ts; V2 plugins use a different API, so
            # bundle plugin.v2.ts here (with @opencode/plugin left external — V2
            # provides that module at runtime) and point services.ocdesk at it.
            free-fallback-v2 = final.runCommand "free-fallback-v2.ts" {
              nativeBuildInputs = [ final.bun ];
            } ''
              bun build ${inputs.ocdesk}/integrations/opencode-free-fallback/plugin.v2.ts \
                --target=bun --external @opencode/plugin --outfile=$out
            '';
          })
        ];
      };
      opencode2 = pkgs.opencode2;
      openchamber = pkgs.openchamber;
      homeManagerModules = [
        ./modules-hm
        ags.homeManagerModules.default
      ];
      nixosSystem =
        folder: extraModules:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs;
            components = ./components;
          };
          system = "x86_64-linux";
          modules = [
            ./modules-nixos
            ./components/host/${folder}
            sops-nix.nixosModules.sops
            syoch-infra.nixosModules.portal
          ]
          ++ extraModules;
        };

    in
    {
      nixosConfigurations.sv01 = nixosSystem "sv01" [
      ];
      nixosConfigurations.laptop = nixosSystem "syoch-nix" [
        vscode-server.nixosModules.default
        (
          { config, pkgs, ... }:
          {
            services.vscode-server.enable = true;
          }
        )
      ];

      nixOnDroidConfigurations.default = nix-on-droid.lib.nixOnDroidConfiguration {
        pkgs = import nixpkgs-2511 { system = "aarch64-linux"; };
        modules = [
          ./components/droid/p30t
          {
            environment.packages = [
              syoch-infra.packages.aarch64-linux.portal-device-agent
            ];
          }
        ];

        home-manager-path = home-manager-2511.outPath;
      };

      # Minimal configuration for initial bootstrap (sshd only).
      # Used to bring up SSH access on a fresh phone, before deploying the full p30t config.
      nixOnDroidConfigurations.initial = nix-on-droid.lib.nixOnDroidConfiguration {
        pkgs = import nixpkgs-2511 { system = "aarch64-linux"; };
        modules = [
          ./components/droid/initial
        ];
        home-manager-path = home-manager-2511.outPath;
      };
      packages.x86_64-linux.opencode2 = opencode2;
      packages.x86_64-linux.openchamber = openchamber;
      packages.x86_64-linux.verify = pkgs.verify;

      # Phase 5 of the verify design: the NextCloud/LDAP venue derived from
      # sv01's service modules (see checks/nc-venue.nix). Built and run with
      # `nix build .#checks.x86_64-linux.nc-venue` — a VM test, so minutes.
      checks.x86_64-linux.nc-venue = import ./checks/nc-venue.nix {
        inherit pkgs inputs;
        lib = nixpkgs.lib;
      };
      packages.x86_64-linux.opencode2-docker = pkgs.dockerTools.buildLayeredImage {
        name = "opencode2";
        tag = opencode2.version;
        contents = pkgs.buildEnv {
          name = "opencode2-root";
          paths = [
            opencode2
            pkgs.glibc
            pkgs.coreutils
            pkgs.bash
          ];
        };
        # bun compiled executables embed the FHS interpreter path
        # (/lib64/ld-linux-x86-64.so.2) and must not be patchelfed (their
        # self-check would break; see packages/opencode2.nix), so expose the
        # store loader at the same path — the same thing NixOS does with nix-ld
        # on the host, and what the verify sandbox does with a bind.
        extraCommands = ''
          mkdir -p lib64
          ln -s ${pkgs.glibc}/lib64/ld-linux-x86-64.so.2 lib64/ld-linux-x86-64.so.2
        '';
        config = {
          Env = [
            "HOME=/tmp"
            "XDG_DATA_HOME=/tmp/xdg-data"
            "XDG_CONFIG_HOME=/tmp/xdg-config"
          ];
          Cmd = [
            "/bin/opencode"
            "--version"
          ];
          WorkingDir = "/tmp";
        };
      };

      packages.x86_64-linux.iso = nixos-generators.nixosGenerate {
        system = "x86_64-linux";
        format = "iso";
        specialArgs = {
          inherit inputs;
        };
        modules = [
          "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
          ./components/host/rescue
          {
            system.stateVersion = "23.11";
          }
        ];
      };
      homeConfigurations."syoch" = home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        extraSpecialArgs = {
          inherit inputs;
        };
        modules = homeManagerModules ++ [ ./components/home/syoch ];
      };
      devShells.x86_64-linux.default = pkgs.mkShell {
        packages = [
          pkgs.amdctl
          pkgs.nix-output-monitor
          pkgs.home-manager
          pkgs.nix-tree
          pkgs.nix-du
          pkgs.ncdu
          pkgs.unzip
          pkgs.wireshark
          pkgs.bun
          pkgs.android-tools
          pkgs.scrcpy
          pkgs.apache-directory-studio
          nix-on-droid.packages.x86_64-linux.nix-on-droid
        ];
      };
    };

}
