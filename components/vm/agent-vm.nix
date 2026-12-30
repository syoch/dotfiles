# NixOS configuration for the agent VMs (laptop.agent / sv01.agent).
#
# Built as qcow2 by nixos-generators and run under libvirt on the respective
# host, attached to vm-laptop / vm-sv01 with a static .5 address, .254 gateway
# and .254 DNS (the host's dnsmasq).
{ lib, pkgs, config, ... }:
let
  cfg = config.os-mod.agent-vm;

  vms = {
    "laptop-agent" = {
      hostName = "laptop";
      address = "10.42.225.5";
      gateway = "10.42.225.254";
      diskSize = 24576;
    };
    "sv01-agent" = {
      hostName = "sv01";
      address = "10.42.224.5";
      gateway = "10.42.224.254";
      diskSize = 12288;
    };
  };
  vm = vms.${cfg.role};

  # Same committed constant as hm-module.opencode.serverPassword (protocol
  # requirement for the local API; Cloudflare Access is the public boundary).
  serverPassword = "HVSetRjgsqIV9ttSIKCGDPKiF8dGreBf";
in
{
  options.os-mod.agent-vm = {
    enable = lib.mkEnableOption "agent VM";
    role = lib.mkOption {
      type = lib.types.enum [ "laptop-agent" "sv01-agent" ];
      description = "Which host this agent VM belongs to.";
    };
  };

  config = lib.mkIf cfg.enable {
    system.stateVersion = "26.05";

    networking.hostName = vm.hostName;
    networking.domain = "agent.syoch.org";
    networking.usePredictableInterfaceNames = false;
    networking.useDHCP = false;
    networking.defaultGateway = vm.gateway;
    networking.nameservers = [ vm.gateway ];
    networking.interfaces.eth0.ipv4.addresses = [
      { address = vm.address; prefixLength = 24; }
    ];

    networking.firewall = {
      enable = true;
      allowedTCPPorts = [ 22 12000 12002 ];
    };

    virtualisation.diskSize = vm.diskSize;

    # Compressed in-memory swap: the VMs previously ran with no swap, causing
    # repeated global OOM kills of the opencode/openchamber runtimes and
    # degraded systemd-oomd PSI handling.
    zramSwap = {
      enable = true;
      memoryPercent = 50;
      algorithm = "zstd";
    };

    users.users.syoch = {
      isNormalUser = true;
      uid = 1000;
      home = "/home/syoch";
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHnHbpQfcpFTH4Pslrx9E5ynXBQ77ckEISR1NTjilb7o syoch@syoch-arch"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGmw/YJksu+6vs7jAmPLfnUz8LWKAo09MhGy1qTPSsCC syoch@syoch-sv01"
      ];
    };
    security.sudo.wheelNeedsPassword = false;
    services.openssh.enable = true;

    systemd.tmpfiles.rules = [
      "d /home/syoch/.ssh 0700 syoch users -"
    ];
    environment.etc."ssh/ssh_config.d/99-github.conf".text = ''
      Host github.com
        User git
        IdentityFile /home/syoch/.ssh/id_ed25519
        IdentitiesOnly yes
    '';
    environment.etc."ssh/ssh_known_hosts".text = ''
      github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
    '';

    environment.systemPackages = with pkgs; [
      rsync
      curl
      git
      sqlite
      jq
    ];

    # OpenCode API server (same config/plugins/MCP as the former host service).
    systemd.services.opencode = {
      description = "OpenCode API (agent VM)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.opencode2}/bin/opencode serve --hostname 0.0.0.0 --port 12000";
        User = "syoch";
        Group = "users";
        WorkingDirectory = "/home/syoch";
        Restart = "on-failure";
        RestartSec = 5;
        MemoryHigh = "1G";
        MemoryMax = "1400M";
      };
      environment = {
        HOME = "/home/syoch";
        XDG_DATA_HOME = "/home/syoch/.local/share";
        OPENCODE_CONFIG_DIR = "/home/syoch/.config/opencode";
        OPENCODE_SERVER_PASSWORD = serverPassword;
        LANG = "C.UTF-8";
      };
    };

    # OpenChamber web UI, proxying the standalone opencode.service on :12000
    # so both UIs talk to the same OpenCode server instance (and the same
    # live session/event state) instead of spawning a second managed one.
    systemd.services.openchamber = {
      description = "OpenChamber web UI (agent VM)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "opencode.service" "network-online.target" ];
      after = [ "opencode.service" "network-online.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.openchamber}/bin/openchamber serve --port 12002 --host 0.0.0.0 --foreground";
        User = "syoch";
        Group = "users";
        WorkingDirectory = "/home/syoch";
        Restart = "on-failure";
        RestartSec = 5;
        MemoryHigh = "2G";
        MemoryMax = "2600M";
      };
      environment = {
        HOME = "/home/syoch";
        XDG_DATA_HOME = "/home/syoch/.local/share";
        OPENCODE_CONFIG_DIR = "/home/syoch/.config/opencode";
        OPENCODE_HOST = "http://127.0.0.1:12000";
        OPENCODE_SKIP_START = "true";
        OPENCODE_SERVER_PASSWORD = serverPassword;
        OPENCHAMBER_UI_PASSWORD = serverPassword;
        LANG = "C.UTF-8";
        NODE_ENV = "production";
      };
    };
  };
}
