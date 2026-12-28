{ config, ... }:
{
  # Drives
  fileSystems."/mnt/windows" = {
    device = "/dev/disk/by-uuid/EC6A27026A26C962";
    fsType = "ntfs3";
    options = [ "nofail" ];
  };
  # Removable USB disk: mount on first access only (never block boot), and use
  # ntfs-3g (FUSE) rather than the kernel ntfs3 driver because ntfs3 mishandles
  # permissions here. A fixed fstab mount plus GVFS/manual ntfs-3g used to stack
  # duplicate fuseblk mounts on /mnt/usbssd, leaving a stale /dev/sdb1 mount
  # that produced repeating Buffer I/O errors after the device disappeared.
  fileSystems."/mnt/usbssd" = {
    device = "/dev/disk/by-uuid/26E8A3ACE8A378A7";
    fsType = "ntfs";
    options = [
      "nofail"
      "x-systemd.automount"
      "x-systemd.idle-timeout=5min"
      "x-systemd.device-timeout=5s"
    ];
  };

  boot.extraModulePackages = [
    config.boot.kernelPackages.evdi
  ];
  boot.supportedFilesystems = [
    "nfs"
    "ntfs"
  ];

  os-mod.nfs-client.enable = true;
  os-mod.nfs-client.mounts."/mnt/NAS" = {
    what = "100.96.100.1:/srv/NAS";
    options = [ "noatime" "timeo=100" "retrans=2" ];
  };
}
