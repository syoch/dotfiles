{ pkgs, config, ... }:
let
  downstreamIntf = config.os-mod.router.downstream.interface;
in
{
  networking.firewall.extraForwardRules = ''
    iifname ${downstreamIntf} oifname br-procon accept
    iifname tailscale0 oifname enp0s31f6 accept
    iifname tailscale0 oifname br-procon accept
    iifname br-procon oifname enp0s31f6 accept
  '';
  networking.hosts."172.18.0.2" = [ "procon.syoch.org" ];
  networking.firewall.trustedInterfaces = [ "br-procon" ];
  environment.systemPackages = [
    pkgs.qemu_kvm
    pkgs.OVMF
    pkgs.e2fsprogs
    pkgs.ffmpeg
  ];
}
