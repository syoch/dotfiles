{ ... }: {
  # Binary cache for the artefacts this repository builds (opencode2,
  # openchamber, their dependency trees). CI fills it from
  # .github/workflows/bump.yml; the packages are prebuilt, so the cache only
  # carries what is not on cache.nixos.org.
  nix.settings.substituters = [
    "https://syoch.cachix.org"
  ];
  nix.settings.trusted-public-keys = [
    "syoch.cachix.org-1:61knnwyMRBXKXHdSVmg/hF3Fs8pZdTprbK3QEOqxa8U="
  ];
}
