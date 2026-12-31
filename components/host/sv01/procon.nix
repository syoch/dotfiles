# Procon VM (libvirt domain on the vm-sv01 bridge).
#
# All procon-specific host declarations live here: domain XML, systemd unit,
# DNS/hosts entry, firewall rules, and cleanup of the legacy br-procon setup.
#
# Migration notes:
#   - Disk, kernel, initrd and serial socket are unchanged from the raw QEMU
#     launch; PCI addresses are pinned to the previous QEMU auto-assignment so
#     the guest keeps enp0s1 and /dev/vda.
#   - The guest's netplan was moved from 172.18.0.2/16 (br-procon) to
#     10.42.224.6/24 (vm-sv01, gateway 10.42.224.254, DNS 10.42.224.254).
#   - Rollback to the pre-libvirt raw QEMU command (after stopping the domain
#     with 'virsh shutdown procon' / 'virsh destroy procon'):
#       cd /srv/NAS/procon
#       sudo qemu-system-x86_64 -machine q35,accel=kvm -cpu host -smp 1 -m 4G \
#         -nographic -vga none -nodefaults \
#         -chardev socket,id=tty,path=/tmp/procon-tty.socket,server=on,wait=off -serial chardev:tty \
#         -chardev stdio,id=mon -mon chardev=mon \
#         -netdev tap,id=n1,ifname=procon-vm20025,script=no,downscript=no,vhost=on \
#         -device virtio-net-pci,netdev=n1 \
#         -drive file=/srv/NAS/procon/procon-r2.qcow2,if=virtio,format=qcow2,discard=unmap,detect-zeroes=unmap \
#         -device virtio-rng-pci -device virtio-balloon-pci \
#         -bios /nix/store/wghi5ga0k8662wp61mwvxcggdiz5xd0f-OVMF-202602-fd/FV/OVMF.fd \
#         -initrd initrd.img-6.8.0-146-generic -kernel vmlinuz-6.8.0-146-generic \
#         -append 'console=ttyS0 root=/dev/vda2 rw'
#     plus restoring the guest netplan address to 172.18.0.2/16, gateway
#     172.18.0.1, and the host br-procon (172.18.0.1/24) / procon-vm20025 tap.
{ lib, pkgs, config, ... }:
let
  vmName = "procon";
  vmUuid = "2d30145a-6fd1-47e5-9c8f-07fed4c4c08a";
  vmBridge = "vm-sv01";
  address = "10.42.224.6";
  downstreamIntf = config.os-mod.router.downstream.interface;

  proconDir = "/srv/NAS/procon";
  domainXml = ''
    <domain type='kvm'>
      <name>${vmName}</name>
      <uuid>${vmUuid}</uuid>
      <memory unit='KiB'>4194304</memory>
      <currentMemory unit='KiB'>4194304</currentMemory>
      <vcpu placement='static'>1</vcpu>
      <os>
        <type arch='x86_64' machine='pc-q35-10.2'>hvm</type>
        <loader readonly='yes' type='rom'>${pkgs.OVMF.fd}/FV/OVMF.fd</loader>
        <kernel>${proconDir}/vmlinuz-6.8.0-146-generic</kernel>
        <initrd>${proconDir}/initrd.img-6.8.0-146-generic</initrd>
        <cmdline>console=ttyS0 root=/dev/vda2 rw</cmdline>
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
          <driver name='qemu' type='qcow2' discard='unmap' detect_zeroes='unmap'/>
          <source file='${proconDir}/procon-r2.qcow2'/>
          <target dev='vda' bus='virtio'/>
          <address type='pci' domain='0x0000' bus='0x00' slot='0x04' function='0x0'/>
        </disk>
        <interface type='bridge'>
          <source bridge='${vmBridge}'/>
          <mac address='52:54:00:12:34:56'/>
          <model type='virtio'/>
          <address type='pci' domain='0x0000' bus='0x00' slot='0x01' function='0x0'/>
        </interface>
        <serial type='unix'>
          <source mode='bind' path='/tmp/procon-tty.socket'/>
          <target port='0'/>
        </serial>
        <rng model='virtio'>
          <backend model='random'>/dev/urandom</backend>
          <address type='pci' domain='0x0000' bus='0x00' slot='0x02' function='0x0'/>
        </rng>
        <memballoon model='virtio'>
          <address type='pci' domain='0x0000' bus='0x00' slot='0x03' function='0x0'/>
        </memballoon>
      </devices>
    </domain>
  '';
in
{
  # dnsmasq reads /etc/hosts, so this resolves procon.syoch.org on the host and
  # for clients using the vm-sv01 resolver (consistent with sv01.agent.syoch.org).
  networking.hosts."${address}" = [ "procon.syoch.org" ];

  networking.firewall.extraForwardRules = ''
    iifname ${downstreamIntf} oifname ${vmBridge} accept
    iifname ${vmBridge} ip saddr ${address} oifname ${downstreamIntf} accept
    iifname tailscale0 oifname enp0s31f6 accept
  '';
  networking.firewall.extraInputRules = ''
    iifname ${vmBridge} ip saddr ${address} tcp dport 22 accept
  '';

  environment.systemPackages = [
    pkgs.qemu_kvm
    pkgs.OVMF
    pkgs.e2fsprogs
    pkgs.ffmpeg
  ];

  environment.etc."libvirt/qemu/${vmName}.xml".text = domainXml;

  # Remove the old standalone bridge/tap so only vm-sv01 carries procon traffic.
  systemd.services."procon-vm-legacy-network-cleanup" = {
    description = "Remove legacy procon br-procon and procon-vm20025 NM profiles";
    wantedBy = [ "multi-user.target" ];
    before = [ "procon-vm.service" ];
    after = [ "NetworkManager.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.bash}/bin/bash -c '${pkgs.networkmanager}/bin/nmcli connection delete br-procon procon-vm20025 >/dev/null 2>&1 || true; ${pkgs.iproute2}/bin/ip link delete br-procon 2>/dev/null || true'";
    };
  };

  systemd.services."procon-vm" = {
    description = "Define and start ${vmName} libvirt domain";
    wantedBy = [ "multi-user.target" ];
    requires = [ "libvirtd.service" ];
    after = [
      "libvirtd.service"
      "NetworkManager.service"
      "vm-network-wait-${vmBridge}.service"
      "procon-vm-legacy-network-cleanup.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.bash}/bin/bash -c '${pkgs.libvirt}/bin/virsh define /etc/libvirt/qemu/${vmName}.xml && (${pkgs.libvirt}/bin/virsh start ${vmName} || true)'";
    };
  };
}