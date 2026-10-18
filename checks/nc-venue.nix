# Tier 1 of Phase 5: a NextCloud/LDAP venue **derived from sv01's modules**.
#
# The sv01 service modules are written for the real machine (acme dns-01 certs,
# nginx, sops secrets, the NAS datadirectory, an sv01-only `nextcloud-occ`
# wrapper, a whiteboard server, the app store, a fetched app). The venue keeps
# the *service definitions* (versions, apps, schema) and overrides everything
# machine-specific — that is the whole point: no hand-written venue, no drift.
#
# `nix build .#checks.x86_64-linux.nc-venue` builds and runs it (minutes, and a
# VM disk image); `nix eval` alone only checks that the options line up.
{
  pkgs,
  lib,
  inputs,
  ...
}:
pkgs.testers.runNixOSTest {
  name = "nc-venue";

  nodes.venue =
    { pkgs, lib, ... }:
    {
      imports = [
        ../modules-nixos/servers.nix
        ../components/host/sv01/services/nextcloud.nix
        ../components/host/sv01/services/openldap.nix
        ../components/host/sv01/services/pgsql.nix
      ];

      # a plain-file stand-in for sops so the modules can be evaluated without
      # the real age key; the files are created by tmpfiles below. freeformType
      # accepts whatever the sv01 modules set (owner/group/mode/sopsFile/...).
      options.sops.secrets = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            freeformType = lib.types.attrsOf lib.types.anything;
            options.path = lib.mkOption {
              type = lib.types.str;
              default = "";
            };
          }
        );
        default = { };
      };

      # ── machine-specific overrides (derive, do not author) ──────────────
      config = {
        # every sops secret the imported modules read, as plain test files
        sops.secrets = lib.genAttrs [
          "nextcloud-admin-password"
          "nextcloud-whiteboard"
          "nextcloud-env"
          "ldap-admin-password"
          "ldap-nextcloud-password"
          "portal-db-password"
          "talk-db-password"
        ] (name: {
          path = lib.mkForce "/run/verify-secrets/${name}";
        });
        systemd.tmpfiles.rules = [
          "d /run/verify-secrets 0700 root root -"
        ]
        ++ lib.mapAttrsToList (name: value: "f /run/verify-secrets/${name} 0644 root root - ${value}") {
          nextcloud-admin-password = "test-admin-password";
          nextcloud-whiteboard = "test-whiteboard-secret";
          nextcloud-env = "NEXTCLOUD_WHITEBOARD_JWT_SECRET_KEY=test-jwt";
          ldap-admin-password = "test-ldap-admin";
          ldap-nextcloud-password = "test-ldap-nextcloud";
          portal-db-password = "test-portal-db";
          talk-db-password = "test-talk-db";
        };

        servers.hosts."nextcloud" = {
          fqdn = lib.mkForce "venue";
          ssl = lib.mkForce null;
        };

        services.nextcloud = {
          https = lib.mkForce false;
          settings.overwriteprotocol = lib.mkForce "http";
          settings.datadirectory = lib.mkForce "/var/lib/nextcloud/data";
          settings.trusted_domains = [
            "venue"
            "localhost"
          ];
          appstoreEnable = lib.mkForce false;
          extraApps = lib.mkForce {
            inherit (pkgs.nextcloud35Packages.apps) deck calendar tasks;
          };
          phpExtraExtensions = lib.mkForce (_: [ ]);
          maxUploadSize = lib.mkForce "512M";
        };
        # sv01-only: needs the machine's nextcloud-occ wrapper and enables Talk etc.
        systemd.services.nextcloud-custom-config.enable = lib.mkForce false;
        services.nextcloud-whiteboard-server.enable = lib.mkForce false;

        # the venue is a single VM, not a public host
        networking.hostName = "venue";
        networking.firewall.enable = false;
        virtualisation.memorySize = 4096;
        virtualisation.diskSize = 4096;
        system.stateVersion = "26.05";
      };
    };

  testScript = ''
    venue.start()
    venue.wait_for_unit("postgresql.service")
    venue.wait_for_unit("phpfpm-nextcloud.service", timeout=300)
    venue.wait_for_unit("nginx.service", timeout=300)
    # The venue is real: NextCloud 35, installed, with deck present, serving HTTP.
    venue.succeed("nextcloud-occ status | grep -q 'installed: true'")
    venue.succeed("nextcloud-occ app:list | grep -q deck")
    venue.succeed(
      "curl -fsS -H 'Host: venue' http://localhost/status.php | grep -q '\"installed\":true'"
    )
    print(venue.succeed("nextcloud-occ status"))
  '';
}
