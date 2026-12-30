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
      allowedTCPPorts = [ 22 12002 ];
    };

    # Shared Nix store (option b): the host owns /nix/store and its DB.
    # Mount the host's store read-only via virtiofs already in the initrd so
    # stage-2 (systemd et al.) can be loaded from it; all Nix commands talk
    # to the host's nix-daemon over ssh-ng instead of a local daemon.
    boot.initrd.kernelModules = [ "virtiofs" ];
    fileSystems."/nix/store" = {
      device = "ro-store";
      fsType = "virtiofs";
      neededForBoot = true;
      options = [ "ro" ];
    };
    nix.settings = {
      store = "ssh-ng://nix-ssh@${vm.gateway}?ssh-key=/root/.ssh/nix-ssh";
      sandbox = false;
      substituters = lib.mkForce [ ];
      trusted-substituters = lib.mkForce [ ];
    };
    systemd.sockets.nix-daemon.enable = false;
    systemd.services.nix-daemon.enable = false;
    systemd.services.nix-gc.enable = false;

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
    # Root-only key for the host's nix.sshServe (ssh-ng remote store).
    # The private half is installed out-of-band at /root/.ssh/nix-ssh (0600)
    # by the shared-store migration; see docs/agent-vm-shared-store.md.
    environment.etc."ssh/ssh_config.d/99-nix-store.conf".text = ''
      Host ${vm.gateway}
        User nix-ssh
        IdentityFile /root/.ssh/nix-ssh
        IdentitiesOnly yes
        BatchMode yes
        StrictHostKeyChecking accept-new
        UserKnownHostsFile /root/.ssh/known_hosts_nix_store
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

    # OpenChamber web UI; it spawns and manages its own OpenCode child
    # (no standalone opencode.service, no :12000 pin).
    systemd.services.openchamber = {
      description = "OpenChamber web UI (agent VM)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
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
        OPENCODE_SERVER_PASSWORD = serverPassword;
        OPENCHAMBER_UI_PASSWORD = serverPassword;
        LANG = "C.UTF-8";
        NODE_ENV = "production";
      };
    };
  };
}
