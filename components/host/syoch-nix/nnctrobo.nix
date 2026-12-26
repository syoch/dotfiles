{ config, ... }: {
  nix.settings.substituters = [
    "https://nnctrobo.cachix.org"
  ];
  nix.settings.trusted-public-keys = [
    "nnctrobo.cachix.org-1:1dKKIMpU2HT8hYTQVOxaE8YGT1rVvHpZNjgkMCrIRzM="
  ];
}
