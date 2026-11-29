# Ghidra / Wine analysis workers on an isolated internal bridge.
#
# The point of this module is a single source of truth for names. Every
# container gets exactly one constant (`networking.nameservers`) and nothing
# else; the IP↔name table lives here, once, in the host's `networking.hosts`
# and dnsmasq answers from it (dnsmasq reads /etc/hosts by default).
#
#   host networking.hosts  →  dnsmasq (binds lo + agent-mcp)
#        ▲                              ▲
#        │                              │ nameserver 10.51.0.1
#   single table                    every container
#
# Why not `.internal`: these names must keep resolving if a worker moves to
# another machine, so they ride the existing split-horizon `syoch.org` zone
# instead of a private TLD that would need a resolver on every host.
#
# Containers are system-scope (NOT under ~). Because nspawn defaults to
# `networking.useHostResolvConf = true` it copies the host's resolv.conf,
# whose `nameserver 127.0.0.1` points at the container itself — hence the
# mkForce false below.
{ config, lib, pkgs, ... }:

let
  cfg = config.os-mod.ghidra-lab;

  bridge = "agent-mcp";
  hostAddress = "10.51.0.1";

  # uid 1000 is this user's uid on the host and inside every container, so
  # files under /var/lib/ghidra-lab are readable and writable from both sides
  # with no group juggling (and no `syoch` membership that would break when a
  # worker moves to another machine).
  labUid = 1000;
  labGid = 100;

  labRoot = "/var/lib/ghidra-lab";

  # Each worker serves FastMCP directly over streamable-http on the bridge.
  # opencode connects to them by name; there is no gateway in between.
  ghidraPort = 8931;
  winePort = 8932;

  pyghidraEnv = pkgs.python3.withPackages (ps: [ ps.pyghidra ps.mcp ]);
  # Same Python env works for the wine MCP server (only `mcp` is used there).
  wineMcpEnv = pyghidraEnv;

  # Served from the store so a caller cannot shadow the server by dropping a
  # file into /workspaces.
  mcpServerScript = ../../../scripts/ghidra_mcp_server.py;

  # Wine prefix lifecycle: golden base + per-job overlay. Store path keeps it
  # out of the caller-writable /workspaces mount.
  winePrefixScript = ../../../scripts/wine-prefix.sh;
  wineMcpScript = ../../../scripts/wine_mcp_server.py;
  # Tiny setuid helper: only mount/umount/clean for job overlays. Built below
  # with pkgs.stdenv and installed setuid-root via security.wrappers, so the
  # MCP server can stay uid 1000 while overlay mounts run as root.
  winePrefixMountSrc = ../../../scripts/wine-prefix-mount.c;

  winePrefixMount = pkgs.stdenv.mkDerivation {
    name = "wine-prefix-mount";
    src = winePrefixMountSrc;
    dontUnpack = true;
    buildInputs = [ pkgs.stdenv.cc ];
    buildPhase = ''
      $CC -O2 -Wno-format-truncation -o wine-prefix-mount $src
    '';
    installPhase = ''
      mkdir -p $out/bin
      cp wine-prefix-mount $out/bin/
    '';
  };

  # The golden prefix's declared dependencies. One verb per line; winetricks
  # applies them once during provisioning. Change this list -> edit the file,
  # re-run `wine-prefix.sh provision` in the container.
  wineVerbs = [
    "# Golden-prefix Winetricks verbs (declared dependencies)."
    "# Add e.g. vcrun2022, dotnet48, dxvk here, one per line."
  ];

  # Single table. Add a name here and every container sees it.
  workers = {
    ghidra = {
      address = "10.51.0.3";
      names = [ "ghidra.syoch.org" "ghidra" ];
    };
    wine = {
      address = "10.51.0.4";
      names = [ "wine.syoch.org" "wine" ];
    };
  };

  workerHosts = lib.mapAttrs' (
    _: w: lib.nameValuePair w.address w.names
  ) workers;
in
{
  options.os-mod.ghidra-lab = {
    enable = lib.mkEnableOption "isolated Ghidra/Wine analysis workers";
  };

  config = lib.mkIf cfg.enable {
    # ── storage: system scope, no home directory involved ────────────────
    # `d` creates, `z` re-applies mode/ownership to an existing entry. Both are
    # needed: `d` alone leaves an already-existing 0700 directory at 0700 (which
    # is how /workspaces ended up unreadable to the other containers). `z` is
    # non-recursive on purpose — `Z` would rewrite modes inside ghidra-cache,
    # i.e. inside the analysis projects pyGhidra writes.
    systemd.tmpfiles.rules = lib.concatMap (
      dir:
      let
        spec = "${dir} 0750 ${toString labUid} ${toString labGid} -";
      in
      [
        "d ${spec}"
        "z ${spec}"
      ]
    ) [
      labRoot
      "${labRoot}/workspaces"
      "${labRoot}/artifacts"
      "${labRoot}/ghidra-cache"
      "${labRoot}/wine"
      "${labRoot}/wine/golden"
      # wine/jobs is NOT here: it is a tmpfs mounted inside wine-worker.
      # A host tmpfiles entry would only create a dir that the mount hides.
    ];

    # ── internal bridge ──────────────────────────────────────────────────
    systemd.network = {
      netdevs."20-${bridge}" = {
        netdevConfig = {
          Kind = "bridge";
          Name = bridge;
        };
      };
      networks."40-${bridge}" = {
        matchConfig.Name = bridge;
        linkConfig = {
          ActivationPolicy = "always-up";
          RequiredForOnline = "no";
        };
        address = [ "${hostAddress}/24" ];
      };
    };

    # ── single name table; dnsmasq reads /etc/hosts by default ───────────
    networking.hosts = workerHosts;

    networking.firewall.interfaces.${bridge} = {
      allowedUDPPorts = [ 53 ];
      # 53 = dnsmasq. Worker MCP ports (8931/8932) are reachable from the host
      # over the bridge; each container opens its own port in its config.
      allowedTCPPorts = [ 53 ];
    };

    # ── ghidra-worker: no egress, pyGhidra on demand ─────────────────────
    containers.ghidra-worker = {
      autoStart = true;
      privateNetwork = true;
      hostBridge = bridge;
      localAddress = "${workers.ghidra.address}/24";
      bindMounts = {
        "/workspaces" = {
          hostPath = "${labRoot}/workspaces";
          isReadOnly = false;
        };
        "/artifacts" = {
          hostPath = "${labRoot}/artifacts";
          isReadOnly = true;
        };
        "/ghidra-cache" = {
          hostPath = "${labRoot}/ghidra-cache";
          isReadOnly = false;
        };
      };
      config = { pkgs, ... }: {
        networking.useHostResolvConf = lib.mkForce false;
        networking.nameservers = [ hostAddress ];
        # No default route: nothing leaves this container. The gateway reaches
        # us over the bridge (same L2), which needs no default route.
        networking.defaultGateway = lib.mkForce null;
        networking.firewall.allowedTCPPorts = [ ghidraPort ];

        users.users.worker = {
          uid = labUid;
          isNormalUser = true;
          home = "/workspaces";
        };

        # pkgs.ghidra ships the PyGhidra Java feature and bin/ghidra-pyghidraRun;
        # the Python half is separate. `mcp` is the official Python SDK that
        # scripts/ghidra_mcp_server.py serves its tools through.
        environment.systemPackages = [
          pkgs.ghidra
          pyghidraEnv
          pkgs.openjdk21
        ];

        # pyGhidra serves its own streamable-http MCP endpoint on the bridge.
        # The JVM stays here with the cache bind mount and uid-1000 ownership.
        # The script comes from the Nix store, not /workspaces —
        # a caller must not be able to shadow the server by dropping a file.
        systemd.services.ghidra-mcp = {
          description = "pyGhidra MCP server (streamable-http)";
          wantedBy = [ "multi-user.target" ];
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          serviceConfig = {
            User = "worker";
            WorkingDirectory = "/workspaces";
            Environment = [
              "GHIDRA_INSTALL_DIR=${pkgs.ghidra}/lib/ghidra"
              "GHIDRA_WORKER_CACHE=/ghidra-cache"
              "JAVA_HOME=${pkgs.openjdk21}"
              "GHIDRA_MCP_TRANSPORT=streamable-http"
              "GHIDRA_MCP_HOST=0.0.0.0"
              "GHIDRA_MCP_PORT=${toString ghidraPort}"
            ];
            ExecStart = "${pyghidraEnv}/bin/python3 ${mcpServerScript}";
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      };
    };

    # ── wine-worker: no egress, throwaway prefix via overlayfs ───────────
    containers.wine-worker = {
      autoStart = true;
      privateNetwork = true;
      hostBridge = bridge;
      localAddress = "${workers.wine.address}/24";
      bindMounts = {
        "/workspaces" = {
          hostPath = "${labRoot}/workspaces";
          isReadOnly = false;
        };
        "/wine" = {
          hostPath = "${labRoot}/wine";
          isReadOnly = false;
        };
      };
      config = { pkgs, ... }: {
        networking.useHostResolvConf = lib.mkForce false;
        networking.nameservers = [ hostAddress ];
        networking.defaultGateway = lib.mkForce null;
        networking.firewall.allowedTCPPorts = [ winePort ];

        # Job prefixes live on tmpfs: overlayfs needs O_TMPFILE on upper/work,
        # which the host bind-mounted /wine filesystem does not provide. The
        # golden prefix stays persistent on /wine/golden (lowerdir); only the
        # throwaway upper/work/merged layers are here. Reboot clears them.
        fileSystems."/wine/jobs" = {
          device = "tmpfs";
          fsType = "tmpfs";
          options = [ "size=2G" "mode=0750" "uid=${toString labUid}" "gid=${toString labGid}" ];
        };

        users.users.worker = {
          uid = labUid;
          isNormalUser = true;
          home = "/workspaces";
        };

        # setuid-root wrapper: scrubs LD_PRELOAD/LD_LIBRARY_PATH/etc. before
        # exec'ing the tiny C helper. The helper only accepts a strict job id
        # and only touches /wine/jobs/<job> and /wine/golden.
        security.wrappers.wine-prefix-mount = {
          owner = "root";
          group = "root";
          setuid = true;
          permissions = "u+rx,g+rx,o+rx";
          source = "${winePrefixMount}/bin/wine-prefix-mount";
        };

        environment.systemPackages = [
          pkgs.wineWow64Packages.stable
          pkgs.winetricks
          pkgs.util-linux # findmnt, for overlay mount checks
          wineMcpEnv # supplies `mcp` (FastMCP)
        ];

        # Declared dependencies of the golden prefix. Rendered into a flat
        # file that wine-prefix.sh reads; edit the list, re-run provision.
        environment.etc."wine-prefix/verbs".text = lib.concatStringsSep "\n" wineVerbs + "\n";

        # Golden prefix is provisioned once. It writes to /wine (uid 1000),
        # so no egress is needed — winetricks verbs that fetch DLLs must be
        # pre-staged; this worker deliberately has no default route.
        systemd.services.wine-prefix-provision = {
          description = "Provision the golden Wine prefix";
          wantedBy = [ "multi-user.target" ];
          after = [ "network-online.target" ];
          serviceConfig = {
            User = "worker";
            Type = "oneshot";
            RemainAfterExit = true;
            Environment = [
              "WINEPREFIX=/wine/golden"
              "WINEARCH=wow64"
              "WINETRICKS_BIN=${pkgs.winetricks}/bin/winetricks"
              "WINE_BIN=${pkgs.wineWow64Packages.stable}/bin/wine"
              "VERBS_FILE=/etc/wine-prefix/verbs"
            ];
            ExecStart = "${pkgs.bash}/bin/bash ${winePrefixScript} provision";
          };
        };

        # FastMCP server exposing the prefix lifecycle as tools. Runs in the
        # worker so the overlay mounts (CAP_SYS_ADMIN) happen in this container,
        # not in opencode or a gateway.
        systemd.services.wine-mcp = {
          description = "Wine prefix MCP server (streamable-http)";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network-online.target"
            "wine-prefix-provision.service"
            "wine-jobs.mount" # /wine/jobs tmpfs
          ];
          wants = [ "network-online.target" ];
          serviceConfig = {
            User = "worker";
            WorkingDirectory = "/workspaces";
            # Overlay mounts run through a tiny setuid-root helper installed
            # via security.wrappers, so no ambient capabilities are needed.
            Environment = [
              "WINE_PREFIX_SCRIPT=${winePrefixScript}"
              "WINE_BASH=${pkgs.bash}/bin/bash"
              "PREFIX_MOUNT_BIN=/run/wrappers/bin/wine-prefix-mount"
              "FINDMNT_BIN=${pkgs.util-linux}/bin/findmnt"
              "WINE_MCP_TRANSPORT=streamable-http"
              "WINE_MCP_HOST=0.0.0.0"
              "WINE_MCP_PORT=${toString winePort}"
            ];
            ExecStart = "${wineMcpEnv}/bin/python3 ${wineMcpScript}";
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      };
    };
  };
}
