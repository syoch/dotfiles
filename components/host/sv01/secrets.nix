{ config, ... }:
{
  sops.defaultSopsFile = ./secrets.yaml;
  sops.age.sshKeyPaths = [
    "/etc/nixos/sv01.key"
  ];
  sops.secrets."networking" = {
    owner = "root";
    path = "/etc/nixos/sv01.nw.env";
  };

  # Base64 of the host's GitHub SSH key, installed into sv01.agent by
  # agent-vm-ssh-key-sv01-agent.service.
  sops.secrets."vm-ssh-key" = {
    owner = "syoch";
    mode = "0400";
  };
  networking.networkmanager.ensureProfiles.environmentFiles = [
    config.sops.secrets."networking".path
  ];
}
