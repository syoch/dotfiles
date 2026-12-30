# Declarative libvirt domain for an agent VM, attached to the host's VM NW bridge.
{ lib, pkgs, config, ... }:
let
  cfg = config.os-mod.agent-vm-host;

  vms = {
    "laptop-agent" = {
      address = "10.42.225.5";
      bridge = "vm-laptop";
      memory = 4096;
      vcpu = 2;
      disk = "/var/lib/libvirt/images/laptop-agent.qcow2";
      # Stable UUID matching the existing libvirt domain: without it, every
      # 'virsh define' generated a fresh UUID and failed with "domain already
      # exists", silently swallowed by the activation unit's '|| true'.
      uuid = "43665cec-4455-4338-8ae0-5724ebf4095b";
      # Public key of the dedicated guest /root/.ssh/nix-ssh key authorised to
      # write to this host's Nix store via nix.sshServe (ssh-ng://). Empty
      # until the laptop.agent shared-store migration generates its key pair.
      nixSshPubKeys = [ ];
    };
    "sv01-agent" = {
      address = "10.42.224.5";
      bridge = "vm-sv01";
      memory = 4096;
      vcpu = 2;
      disk = "/var/lib/libvirt/images/sv01-agent.qcow2";
      uuid = "a8f2a439-d6b6-4334-aad5-26f2ba7f876d";
      nixSshPubKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEGwd40q/dxryPveMnOmaglB/Mw/7t9tbBXivSs0nur9 nix-ssh-sv01-agent"
      ];
    };
  };
  vm = vms.${cfg.role};
  # Must match fileSystems."/nix/store".device in components/vm/agent-vm.nix.
  storeTag = "ro-store";

  # The host owns the single Nix store and DB. The guest reads the store
  # read-only through virtiofs and performs Nix operations over ssh-ng.
  # Since a remote store cannot create GC roots on the host (Nix #11812),
  # this unit periodically registers the guest's current system generation
  # as a host GC root so nix-collect-garbage cannot delete its closure.
  gcrootSyncScript = pkgs.writeShellScript "agent-vm-gcroots-${cfg.role}" ''
    set -euo pipefail
    target=$(${pkgs.openssh}/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
      syoch@${vm.address} 'readlink -f /nix/var/nix/profiles/system')
    if [ -z "$target" ] || [ "''${target#/nix/store/}" = "$target" ]; then
      echo "agent-vm-gcroots-${cfg.role}: unexpected guest system path: $target" >&2
      exit 1
    fi
    /run/wrappers/bin/sudo -n ${pkgs.nix}/bin/nix-store --add-root \
      /nix/var/nix/gcroots/agent-vm-${cfg.role}-system --realise "$target"
  '';

  # Install the host's GitHub SSH key (SOPS-encrypted) into the agent VM,
  # together with the public github.com ssh config and host key.
  keyInstallScript = pkgs.writeShellScript "agent-vm-ssh-key-${cfg.role}" ''
    set -euo pipefail
    target="syoch@${vm.address}"
    ssh_opts="-o BatchMode=yes -o StrictHostKeyChecking=accept-new"
    ready=0
    for i in $(seq 1 30); do
      if ${pkgs.openssh}/bin/ssh $ssh_opts "$target" true >/dev/null 2>&1; then
        ready=1
        break
      fi
      sleep 2
    done
    if [ "$ready" -ne 1 ]; then
      echo "WARNING: ${cfg.role} is unreachable; skipping SSH key install" >&2
      exit 0
    fi
    ${pkgs.openssh}/bin/ssh $ssh_opts "$target" 'mkdir -p /home/syoch/.ssh && chmod 700 /home/syoch/.ssh'
    ${pkgs.coreutils}/bin/base64 -d ${config.sops.secrets."vm-ssh-key".path} \
      | ${pkgs.openssh}/bin/ssh -o BatchMode=yes "$target" \
        'install -m 600 -o syoch -g users /dev/stdin /home/syoch/.ssh/id_ed25519 && ssh-keygen -y -f /home/syoch/.ssh/id_ed25519 > /home/syoch/.ssh/id_ed25519.pub'
    ${pkgs.openssh}/bin/ssh -o BatchMode=yes "$target" 'printf "%s\n" "Host github.com" "  User git" "  IdentityFile /home/syoch/.ssh/id_ed25519" "  IdentitiesOnly yes" > /home/syoch/.ssh/config && chmod 600 /home/syoch/.ssh/config'
    ${pkgs.openssh}/bin/ssh -o BatchMode=yes "$target" 'printf "%s\n" "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl" > /home/syoch/.ssh/known_hosts && chmod 600 /home/syoch/.ssh/known_hosts'
  '';

  domainXml = ''
    <domain type='kvm'>
      <name>${cfg.role}</name>
      <uuid>${vm.uuid}</uuid>
      <memory unit='KiB'>${toString (vm.memory * 1024)}</memory>
      <currentMemory unit='KiB'>${toString (vm.memory * 1024)}</currentMemory>
      <vcpu placement='static'>${toString vm.vcpu}</vcpu>
      <memoryBacking>
        <source type='memfd'/>
        <access mode='shared'/>
      </memoryBacking>
      <os>
        <type arch='x86_64'>hvm</type>
        <boot dev='hd'/>
      </os>
      <features>
        <acpi/>
        <apic/>
      </features>
      <cpu mode='host-passthrough'/>
      <clock offset='utc'/>
      <on_poweroff>destroy</on_poweroff>
      <on_reboot>restart</on_reboot>
      <on_crash>destroy</on_crash>
      <devices>
        <emulator>${pkgs.qemu_kvm}/bin/qemu-system-x86_64</emulator>
        <disk type='file' device='disk'>
          <driver name='qemu' type='qcow2'/>
          <source file='${vm.disk}'/>
          <target dev='vda' bus='virtio'/>
        </disk>
        <filesystem type='mount' accessmode='passthrough'>
          <driver type='virtiofs'/>
          <source dir='/nix/store'/>
          <target dir='${storeTag}'/>
          <readonly/>
        </filesystem>
        <interface type='bridge'>
          <source bridge='${vm.bridge}'/>
          <model type='virtio'/>
        </interface>
        <serial type='pty'/>
        <console type='pty' target_port='0'/>
        <rng model='virtio'>
          <backend model='random'>/dev/urandom</backend>
        </rng>
      </devices>
    </domain>
  '';
in
{
  options.os-mod.agent-vm-host = {
    enable = lib.mkEnableOption "agent VM libvirt domain on this host";
    role = lib.mkOption {
      type = lib.types.enum [ "laptop-agent" "sv01-agent" ];
      description = "Which agent VM to run on this host.";
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.libvirtd.enable = true;
    virtualisation.libvirtd.qemu.vhostUserPackages = [ pkgs.virtiofsd ];

    # Guest -> host Nix remote store (ssh-ng) and GC root sync SSH.
    nix.sshServe = {
      enable = true;
      protocol = "ssh-ng";
      write = true;
      trusted = true;
      keys = vm.nixSshPubKeys;
    };
    networking.firewall.extraInputRules = ''
      iifname ${vm.bridge} ip saddr ${vm.address} tcp dport 22 accept
    '';

    environment.etc."libvirt/qemu/${cfg.role}.xml".text = domainXml;

    systemd.services."agent-vm-${cfg.role}" = {
      description = "Define and start ${cfg.role} libvirt domain";
      wantedBy = [ "multi-user.target" ];
      requires = [ "libvirtd.service" ];
      after = [ "libvirtd.service" "NetworkManager.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Fail visibly if 'virsh define' fails; tolerate 'virsh start' when
        # the domain is already running.
        ExecStart = "${pkgs.bash}/bin/bash -c '${pkgs.libvirt}/bin/virsh define /etc/libvirt/qemu/${cfg.role}.xml && (${pkgs.libvirt}/bin/virsh start ${cfg.role} || true)'";
      };
    };

    systemd.services."agent-vm-ssh-key-${cfg.role}" = {
      description = "Install GitHub SSH key into ${cfg.role}";
      wantedBy = [ "multi-user.target" ];
      after = [ "agent-vm-${cfg.role}.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "syoch";
        Group = "users";
        ExecStart = keyInstallScript;
      };
    };

    systemd.services."agent-vm-gcroots-${cfg.role}" = {
      description = "Register ${cfg.role} system generation as host GC root";
      after = [ "nix-daemon.service" "agent-vm-${cfg.role}.service" ];
      serviceConfig = {
        Type = "oneshot";
        User = "syoch";
        Group = "users";
        ExecStart = gcrootSyncScript;
      };
    };
    systemd.timers."agent-vm-gcroots-${cfg.role}" = {
      description = "Periodically sync ${cfg.role} host GC root";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "15min";
      };
    };
  };
}
