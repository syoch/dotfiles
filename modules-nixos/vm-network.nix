# VM network: 10.42.224.0/21 (inside the existing 10.42.0.0/16 LAN range)
#
#   10.42.224.0/24  sv01   (host .254)
#   10.42.225.0/24  laptop (host .254)
#   10.42.226-231.0/24 reserved for future hosts / VMs
#
# Every VM uses its own host (.254) as default gateway and DNS resolver.
# Internet egress is NATed on that host only; cross-host traffic between
# agent VMs goes over Tailscale subnet routes without NAT.
{ lib, pkgs, config, ... }:
let
  cfg = config.os-mod.vm-network;
  domain = "syoch.org";

  vmHosts = {
    "10.42.224.5" = [ "sv01.agent.${domain}" ];
    "10.42.225.3" = [
      "ghidra.mcp.${domain}"
      "ghidra.${domain}"
      "ghidra-worker.containers"
    ];
    "10.42.225.4" = [
      "wine.mcp.${domain}"
      "wine.${domain}"
      "wine-worker.containers"
    ];
    "10.42.225.5" = [ "laptop.agent.${domain}" ];
    "10.42.225.254" = [ "mcp.${domain}" ];
  };

  hosts = {
    sv01 = {
      address = "10.42.224.5";
      bridge = "vm-sv01";
      hostAddress = "10.42.224.254";
      uplink = "enp0s31f6";
      advertiseRoute = "10.42.224.0/24";
    };
    laptop = {
      address = "10.42.225.5";
      bridge = "vm-laptop";
      hostAddress = "10.42.225.254";
      uplink = "wlo1";
      advertiseRoute = "10.42.225.0/24";
    };
  };
  host = hosts.${cfg.role};
in
{
  options.os-mod.vm-network = {
    enable = lib.mkEnableOption "VM network (10.42.224.0/21)";
    role = lib.mkOption {
      type = lib.types.enum [ "sv01" "laptop" ];
      description = "Which /24 slice of the VM network this host provides.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Single name table shared by both hosts; dnsmasq reads /etc/hosts.
    networking.hosts = vmHosts;

    boot.kernel.sysctl = {
      "net.ipv4.conf.all.forwarding" = 1;
    } // lib.optionalAttrs (cfg.role == "laptop") {
      # Preserve the old vm-lab bridge filtering behaviour on laptop only.
      "net.bridge.bridge-nf-call-iptables" = 0;
      "net.bridge.bridge-nf-call-ip6tables" = 0;
      "net.bridge.bridge-nf-call-arptables" = 0;
    };

    # Allow the agent VM to reach the host's playwright-mcp on :8931.
    networking.firewall.extraInputRules = ''
      iifname ${host.bridge} ip saddr ${host.address} tcp dport 8931 accept
    '';

    # Listen on the VM bridge and allow DNS to the host resolver.
    services.dnsmasq.settings.interface = host.bridge;
    networking.firewall.interfaces.${host.bridge} = {
      allowedUDPPorts = [ 53 ];
      allowedTCPPorts = [ 53 ];
    };

    # sv01 uses the nftables firewall (RouterNAT already masquerades uplink).
    # Laptop uses the iptables firewall, where extraForwardRules is ignored;
    # networking.nat provides both FORWARD accept and uplink masquerade.
    networking.firewall.extraForwardRules = lib.mkIf (cfg.role == "sv01") ''
      iifname ${host.bridge} oifname ${host.uplink} accept
      iifname ${host.bridge} oifname tailscale0 accept
      iifname tailscale0 oifname ${host.bridge} accept
    '';

    # Leave externalInterface unset so NAT follows the current default route
    # (wlo1 / USB Ethernet) without breaking on uplink changes.
    networking.nat = lib.mkIf (cfg.role == "laptop") {
      enable = true;
      internalInterfaces = [ host.bridge ];
    };

    # Both hosts run NetworkManager (systemd-networkd is inactive).
    networking.networkmanager.ensureProfiles.profiles.${host.bridge} = {
      connection.id = host.bridge;
      connection.type = "bridge";
      connection.interface-name = host.bridge;
      ipv4 = {
        method = "manual";
        addresses = "${host.hostAddress}/24";
      };
      bridge = {
        stp = false;
      };
    };

    # NetworkManager creates the bridge asynchronously; dnsmasq --test in its
    # pre-start fails if the interface does not exist yet on the first switch.
    systemd.services."vm-network-wait-${host.bridge}" = {
      description = "Wait for VM bridge ${host.bridge}";
      wantedBy = [ "multi-user.target" ];
      before = [ "dnsmasq.service" ];
      after = [ "NetworkManager-ensure-profiles.service" "NetworkManager.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.bash}/bin/bash -c 'for i in $(seq 1 50); do ip link show ${host.bridge} >/dev/null 2>&1 && break; sleep 0.2; done; ip link show ${host.bridge} >/dev/null 2>&1 || exit 1; nmcli connection up ${host.bridge} >/dev/null 2>&1 || true'";
      };
      path = [ pkgs.iproute2 pkgs.networkmanager ];
    };

    # Laptop's own /24 is nested inside sv01's advertised 10.42.0.0/16, which
    # Tailscale installs in table 52 (rule 5270) ahead of the main table.
    # Keep local VM NW traffic on the bridge instead of sending it to sv01.
    systemd.services."vm-network-local-route" = lib.mkIf (cfg.role == "laptop") {
      description = "Keep laptop VM NW slice local ahead of Tailscale table 52";
      wantedBy = [ "multi-user.target" ];
      after = [ "NetworkManager.service" "tailscaled.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.bash}/bin/bash -c 'ip rule add to ${host.advertiseRoute} pref 100 lookup main || true'";
      };
      path = [ pkgs.iproute2 ];
    };

    # sv01 has a directly connected 10.42.0.0/16 LAN, so Tailscale's rule 105
    # (lookup main suppress_prefixlength 0) catches the laptop's 10.42.225.0/24
    # before Tailscale's rule 5270 (table 52). Prefer table 52 for that slice.
    systemd.services."vm-network-tailscale-route" = lib.mkIf (cfg.role == "sv01") {
      description = "Route laptop VM NW slice via Tailscale before local LAN";
      wantedBy = [ "multi-user.target" ];
      after = [ "NetworkManager.service" "tailscaled.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.bash}/bin/bash -c 'ip rule add to ${hosts.laptop.advertiseRoute} pref 100 lookup 52 || true'";
      };
      path = [ pkgs.iproute2 ];
    };
  };
}
