# Tier 1+3 of Phase 5: a NextCloud/LDAP venue **derived from sv01's modules**,
# plus an integration test that drives the **real** NextCloud Deck tool against
# it (through the real role registry).
#
# The sv01 service modules are written for the real machine (acme dns-01 certs,
# nginx, sops secrets, the NAS datadirectory, an sv01-only `nextcloud-occ`
# wrapper, a whiteboard server, the app store, a fetched app). The venue keeps
# the *service definitions* (versions, apps, schema) and overrides everything
# machine-specific — that is the whole point: no hand-written venue, no drift.
#
# `nix build .#checks.x86_64-linux.nc-venue` builds and runs it (about a minute).
{
  pkgs,
  lib,
  inputs,
  ...
}:
let
  # The real tool sources plus an identity stub for @opencode-ai/plugin: the
  # helper is a no-op at runtime (`tool({...})` returns its argument), so only
  # its presence matters for the import to resolve.
  pluginSrc = pkgs.runCommand "verify-plugin-src" { } ''
    mkdir -p $out/tools $out/node_modules/@opencode-ai/plugin
    cp ${../modules-hm/apps/opencode/role-registry.ts} $out/role-registry.ts
    cp ${../modules-hm/apps/opencode/tools/nextcloud-deck.ts} $out/tools/nextcloud-deck.ts

    cat > $out/node_modules/@opencode-ai/plugin/package.json <<'JSON'
    { "name": "@opencode-ai/plugin", "version": "0.0.0-test", "type": "module", "main": "index.js" }
    JSON

    cat > $out/node_modules/@opencode-ai/plugin/index.js <<'JS'
    const chain = new Proxy(function () {}, { get: () => chain, apply: () => chain })
    export const tool = Object.assign((x) => x, { schema: chain })
    JS

    cat > $out/drive.ts <<'TS'
    // Drive the REAL NextCloud Deck tool through the REAL role registry against
    // this venue. No opencode server and no plugin packaging: our code + a real
    // NextCloud. `bun drive.ts <action> [title]`
    process.env.OPENCODE_DB = process.env.OPENCODE_DB ?? "/root/verify.db"

    const { openRegistry } = await import("./role-registry.ts")
    const deck = (await import("./tools/nextcloud-deck.ts")).default

    const reg = await openRegistry()
    reg.upsert({
      project: "venue",
      role: "venue-lead",
      session_id: "ses_venue",
      nc_uid: "test-role",
      nc_secret: "test-role-pass",
      description: null,
      is_leader: 1,
    })

    const args = { action: process.argv[2] ?? "boards" }
    if (process.argv[3]) args.title = process.argv[3]

    const out = await deck.execute(args, { sessionID: "ses_venue" })
    console.log(typeof out === "string" ? out : JSON.stringify(out))
    reg.close()
    TS
  '';
in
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
          # nixpkgs defaults this to "<home>/data"; sv01 points it at the NAS, and
          # NextCloud refuses to run when .ncdata is not in the configured dir.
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

        # the real tool + its driver, so the integration test runs our code
        environment.systemPackages = [
          pkgs.bun
          pkgs.sqlite
        ];
        environment.etc."verify-plugin".source = pluginSrc;

        # the venue is a single VM, not a public host. NextCloud's vhost is the
        # derived host name, so the VM must resolve it to itself.
        networking.hostName = "venue";
        networking.extraHosts = "127.0.0.1 venue";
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

    # ── the derived venue is real ───────────────────────────────────────────
    venue.succeed("nextcloud-occ status | grep -q 'installed: true'")
    venue.succeed("nextcloud-occ app:enable deck")
    print(venue.succeed("nextcloud-occ status"))

    # a role user; Deck already has its welcome board (id 1) to work in
    venue.succeed("OC_PASS=test-role-pass nextcloud-occ user:add --password-from-env test-role")

    # ── integration: the REAL tool against this venue ───────────────────────
    drive = "cd /etc/verify-plugin && NEXTCLOUD_URL=http://venue bun drive.ts"
    print(venue.succeed(drive + " boards"))
    venue.succeed(drive + " boards | grep -q 'board 1'")

    print(venue.succeed(drive + " create 'E2E card'"))
    venue.succeed(drive + " create 'E2E card' | grep -q 'E2E card'")
    # the card really exists in NextCloud (diagnostic: which stack holds it)
    print(
      venue.execute(
        "curl -sS -u test-role:test-role-pass -H 'OCS-APIRequest: true' "
        "'http://venue/ocs/v2.php/apps/deck/api/v1.0/boards/1/stacks?format=json' | head -c 600"
      )
    )

    print(venue.succeed(drive + " mine"))
    venue.succeed(drive + " mine | grep -q 'E2E card'")
  '';
}
