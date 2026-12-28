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

  inputs.vscode-server.url = "github:nix-community/nixos-vscode-server";

  # openchamber / opencode 2.x are consumed as upstream release artefacts
  # (npm tarball + GitHub release binary) instead of source builds: the
  # upstream flake's source build cost ~80 minutes per bump. See packages/.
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
        config.allowUnfreePredicate =
          pkg:
          builtins.elem (pkgs.lib.getName pkg) [
            "reaper"
            "vital"
            "displaylink"
            "tetrio-desktop"
          ];
        overlays = [
          (final: prev: rec {
            unstable = import nixpkgs-unstable {
              inherit (final) system;
              config.allowUnfreePredicate =
                pkg:
                builtins.elem (pkgs.lib.getName pkg) [
                  "vscode"
                  "tetrio-desktop"
                ];
            };
            libreoffice = unstable.libreoffice;

            # OpenCode 2.x CLI from the upstream release tarball (prebuilt:
            # ~15 seconds to build; the source build took ~15 minutes).
            opencode2 = final.callPackage ./packages/opencode-prebuilt { };
            # OpenChamber web server from the published npm tarball. Its
            # @opencode/client pin decides which opencode2 is used; both
            # versions live in nix/versions.json (scripts/bump updates them).
            # Bun must be >= 1.4.4 (nixos-26.05 ships 1.3.13, which crashes
            # the server at startup).
            openchamber = final.callPackage ./packages/openchamber-prebuilt {
              bun = final.unstable.bun;
              inherit (final) opencode2;
            };
            # Desktop (GUI) releases from upstream .deb packages. Their versions
            # are independent of the CLI / web server pin, so they live in
            # nix/desktop-versions.json rather than nix/versions.json.
            opencodeDesktop = final.callPackage ./packages/opencode-desktop { };
            openchamberDesktop = final.callPackage ./packages/openchamber-desktop { };
            verify = final.callPackage ./packages/verify { };
            pipeasio = final.callPackage ./packages/pipeasio { };
          })
        ];
      };
      homeManagerModules = [
        ./modules-hm
        ags.homeManagerModules.default
      ];
      nixosSystem =
        folder: extraModules:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs;
            inherit pkgs;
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

      agentVmModules = role: [
        ./components/vm/agent-vm.nix
        {
          os-mod.agent-vm.enable = true;
          os-mod.agent-vm.role = role;
        }
      ];
      agentVmImage =
        role:
        nixos-generators.nixosGenerate {
          inherit pkgs;
          system = "x86_64-linux";
          format = "qcow";
          specialArgs = { inherit inputs; };
          modules = agentVmModules role;
        };
      # Same module set as the qcow2 images, exposed so each agent VM can apply
      # config changes in-place with nixos-rebuild instead of regenerating and
      # migrating the whole qcow2 image.
      agentVmSystem =
        role:
        nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit inputs pkgs; };
          modules = agentVmModules role ++ [
            # Mirror nixos-generators' qcow format base so an in-place
            # nixos-rebuild stays equivalent to the generated qcow2 image.
            (
              { lib, modulesPath, ... }:
              {
                imports = [ "${modulesPath}/profiles/qemu-guest.nix" ];
                fileSystems."/" = {
                  device = "/dev/disk/by-label/nixos";
                  autoResize = true;
                  fsType = "ext4";
                };
                boot.growPartition = true;
                boot.kernelParams = [ "console=ttyS0" ];
                boot.loader.grub.device = lib.mkDefault "/dev/vda";
                boot.loader.timeout = 0;
              }
            )
          ];
        };
    in
    {
      nixosConfigurations.laptop-agent = agentVmSystem "laptop-agent";
      nixosConfigurations.sv01-agent = agentVmSystem "sv01-agent";
      nixosConfigurations.sv01 = nixosSystem "sv01" [
        home-manager.nixosModules.default
        {
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            extraSpecialArgs = {
              inherit pkgs;
              inherit inputs;
            };

            users.syoch = {
              imports = homeManagerModules ++ [ ./components/home/sv01-syoch ];
            };
          };
        }
      ];

      nixosConfigurations.laptop = nixosSystem "syoch-nix" [
        vscode-server.nixosModules.default
        { services.vscode-server.enable = true; }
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
      packages.x86_64-linux.opencode2 = pkgs.opencode2;
      packages.x86_64-linux.openchamber = pkgs.openchamber;
      packages.x86_64-linux.opencode-desktop = pkgs.opencodeDesktop;
      packages.x86_64-linux.openchamber-desktop = pkgs.openchamberDesktop;
      packages.x86_64-linux.verify = pkgs.verify;
      packages.x86_64-linux.pipeasio = pkgs.pipeasio;

      packages.x86_64-linux.opencode2-docker = pkgs.dockerTools.buildLayeredImage {
        name = "opencode2";
        tag = pkgs.opencode2.version;
        contents = pkgs.buildEnv {
          name = "opencode2-root";
          paths = [
            pkgs.opencode2
            pkgs.glibc
            pkgs.coreutils
            pkgs.bash
          ];
        };
        # The prebuilt opencode binary has its ELF interpreter re-pointed at
        # the store loader by packages/opencode-prebuilt, so nothing has to
        # expose /lib64 here (or anywhere else).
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

      packages.x86_64-linux.laptop-agent-qcow2 = agentVmImage "laptop-agent";
      packages.x86_64-linux.sv01-agent-qcow2 = agentVmImage "sv01-agent";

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
          inherit pkgs;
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
          pkgs.ncdu
          pkgs.unzip
          pkgs.wireshark
          pkgs.nodejs
          pkgs.ripgrep
        ];
      };
    };

}
