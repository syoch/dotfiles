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
  # The real plugin tree plus an identity stub for @opencode-ai/plugin: the
  # helper is a no-op at runtime (`tool({...})` returns its argument), so only
  # its presence matters for the import to resolve. The V2 runtime provides
  # `@opencode/plugin` itself (that is what the plugin entrypoints import).
  pluginSrc = pkgs.runCommand "verify-plugin-src" { } ''
    mkdir -p $out
    cp -r ${../modules-hm/apps/opencode} $out/plugin
    chmod -R u+w $out/plugin
    rm -rf $out/plugin/node_modules $out/plugin/role-registry.test.ts
    mkdir -p $out/plugin/node_modules/@opencode-ai/plugin

    cat > $out/plugin/node_modules/@opencode-ai/plugin/package.json <<'JSON'
    { "name": "@opencode-ai/plugin", "version": "0.0.0-test", "type": "module", "main": "index.js" }
    JSON

    cat > $out/plugin/node_modules/@opencode-ai/plugin/index.js <<'JS'
    const chain = new Proxy(function () {}, { get: () => chain, apply: () => chain })
    export const tool = Object.assign((x) => x, { schema: chain })
    JS

    mkdir -p $out/scenarios
    # NOTE: a single-file path input lands in the store as "<hash>-<basename>",
    # so the destination name must be given explicitly.
    cp ${../.agents/verify/scenarios/deck-role.json} $out/scenarios/deck-role.json
    cp ${../.agents/verify/mock_llm.ts} $out/mock_llm.ts

    cat > $out/oc-config.json <<'JSON'
    {
      "$schema": "https://opencode.ai/config.json",
      "provider": {
        "mock": {
          "npm": "@ai-sdk/openai-compatible",
          "name": "mock",
          "options": { "baseURL": "http://127.0.0.1:8791", "apiKey": "MOCK" },
          "models": { "echo": { "name": "Echo" } }
        }
      }
    }
    JSON

    cat > $out/drive.ts <<'TS'
    // Drive the REAL NextCloud Deck tool through the REAL role registry against
    // this venue. No opencode server and no plugin packaging: our code + a real
    // NextCloud. `bun drive.ts <action> [title]`
    process.env.OPENCODE_DB = process.env.OPENCODE_DB ?? "/root/verify.db"

    const { openRegistry } = await import("./plugin/role-registry.ts")
    const deck = (await import("./plugin/tools/nextcloud-deck.ts")).default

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

    cat > $out/seed-roles.ts <<'TS'
    // Seed the role registry with the two roles the E2E scenario uses.
    const { openRegistry } = await import("./plugin/role-registry.ts")
    const reg = await openRegistry()
    reg.upsert({
      project: "venue",
      role: "venue-a",
      session_id: "ses_a",
      nc_uid: "test-role",
      nc_secret: "test-role-pass",
      description: null,
      is_leader: 1,
    })
    reg.upsert({
      project: "venue",
      role: "venue-b",
      session_id: "ses_b",
      nc_uid: "test-role",
      nc_secret: "test-role-pass",
      description: null,
      is_leader: 0,
    })
    console.log(JSON.stringify(reg.allRoles()))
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

        # the real plugins/tools + drivers (so the tests run our code) and
        # opencode2 (the runtime under test)
        environment.systemPackages = [
          pkgs.bun
          pkgs.sqlite
          pkgs.opencode2
        ];
        environment.etc."verify".source = pluginSrc;

        # the agent runtime under test, running like the real deployment does
        systemd.services.opencode = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${pkgs.opencode2}/bin/opencode serve --hostname 127.0.0.1 --port 12000";
            Environment = [
              "OPENCODE_SERVER_PASSWORD=test"
              "OPENCODE_CONFIG=/etc/verify/oc-config.json"
              "XDG_DATA_HOME=/root/.local/share"
              "XDG_CONFIG_HOME=/root/.config"
              "NEXTCLOUD_URL=http://venue"
              # systemd services have no HOME; the role registry falls back to
              # $HOME/.local/share/opencode/opencode.db
              "HOME=/root"
            ];
            Restart = "no";
          };
        };

        # the scripted provider the agent talks to (deterministic and offline).
        # Reference the store path directly: /etc is not guaranteed to be
        # populated when an early-boot service starts.
        systemd.services.mock-llm = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${pkgs.bun}/bin/bun ${pluginSrc}/mock_llm.ts";
            Environment = [
              "MOCK_PORT=8791"
              "MOCK_SCENARIO=${pluginSrc}/scenarios/deck-role.json"
              "MOCK_LOG=/root/mock-requests.jsonl"
            ];
            Restart = "no";
          };
        };

        # unpatched (bun) binaries embed /lib64/ld-linux-x86-64.so.2; NixOS
        # provides it through nix-ld, exactly like the host does (including the
        # library path — without it the binary starts but cannot load libc).
        programs.nix-ld.enable = true;
        programs.nix-ld.libraries = with pkgs; [
          stdenv.cc.cc
          openssl
          gobject-introspection
          nss
          nspr
        ];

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
    drive = "cd /etc/verify && NEXTCLOUD_URL=http://venue bun drive.ts"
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

    # ── E2E: the real opencode server, the real plugins, the mock provider ──
    venue.wait_for_unit("mock-llm.service")
    venue.succeed("mkdir -p /root/.config/opencode/plugins /root/.local/share/opencode")
    for p in ["roles.v2.ts", "tools.v2.ts", "agents-bridge.v2.ts"]:
        venue.succeed("ln -sfn /etc/verify/plugin/" + p + " /root/.config/opencode/plugins/" + p)

    # start the runtime (it creates the DB schema), then seed the two roles into
    # that DB — a fresh DB must be opencode's, not ours
    venue.succeed("systemctl restart opencode")
    venue.wait_for_unit("opencode.service")
    venue.wait_until_succeeds(
      "curl -fsS -u opencode:test 'http://127.0.0.1:12000/api/plugin?directory=/root' | grep -q roles",
      timeout=120,
    )
    print(
      venue.succeed(
        "OPENCODE_DB=/root/.local/share/opencode/opencode.db bun /etc/verify/seed-roles.ts"
      )
    )

    # the mock drives: nextcloud_deck (create) -> role_send (venue-b) -> final
    out = venue.succeed(
      "OPENCODE_SERVER_PASSWORD=test ${pkgs.opencode2}/bin/opencode run "
      "--server http://127.0.0.1:12000 --model mock/echo --session ses_a "
      "'share the deck task with venue-b'"
    )
    print(out)
    assert "DECK-SHARED-AND-RELAYED" in out, "the scripted final turn never arrived:\n" + out

    # the agent really created the card in the venue's NextCloud (an independent
    # client — note the Deck quirk: stacks live under /index.php, not /ocs/v2.php)
    venue.succeed(
      "curl -fsS -u test-role:test-role-pass -H 'OCS-APIRequest: true' "
      "-H 'Accept: application/json' -A 'Mozilla/5.0' "
      "'http://venue/index.php/apps/deck/api/v1.0/boards/1/stacks?format=json' | grep -q 'E2E card'"
    )
    # …and the relayed message reached the target session's model request
    print(venue.succeed("grep -c 'deck card E2E card is ready' /root/mock-requests.jsonl"))
  '';
}
