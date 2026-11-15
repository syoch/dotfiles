{
  lib,
  stdenv,
  cmake,
  ninja,
  pkg-config,
  fetchFromGitHub,
  wineWow64Packages,
  pkgsCross,
  pipewire,
  qt6,
  yaml-cpp,
  libarchive,
  zlib,
}:

# PipeASIO — ASIO-to-PipeWire driver for Wine/Proton, plus its Qt manager.
#
# NixOS note: the upstream "system-wide" install (cmake --install --prefix /usr)
# assumes it can drop the driver into Wine's own lib/wine directory
# (/usr/lib/wine on Arch). Here Wine lives read-only in /nix/store, so that
# directory does not exist and cannot be written. nixpkgs' wine ships the whole
# SDK (winegcc/winebuild, include/, lib/wine/<arch>-windows import libraries),
# so the driver builds against it; the unixlib's Wine-side lookup is satisfied
# at run time with WINEDLLPATH=<this package>/lib/wine, which
# pipeasio-register and pipeasio-manage set for the prefixes they touch.
stdenv.mkDerivation (finalAttrs: {
  pname = "pipeasio";
  version = "1.10.0";

  src = fetchFromGitHub {
    owner = "M0n7y5";
    repo = "pipeasio";
    tag = "v${finalAttrs.version}";
    hash = "sha256-eshgze/3awp0iJBSonUlZ/URXvbJ2cYMC72Ewiuf70I=";
  };

  # The driver is two halves, the layout Wine uses for its own builtins: a PE
  # front end (x86_64-windows/pipeasio64.dll) linked by winegcc against Wine's
  # headers and import libraries, and a unixlib (x86_64-unix/pipeasio64.so)
  # built with the host compiler against libpipewire-0.3. The PE half needs a
  # mingw cross compiler; the Wine SDK comes from wineWow64Packages.stable.
  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    qt6.wrapQtAppsHook
    wineWow64Packages.stable
    pkgsCross.mingwW64.stdenv.cc
  ];

  # pipewire for the driver's unixlib; Qt6/yaml-cpp/libarchive/zlib for the
  # manager and its settings panel.
  buildInputs = [
    pipewire
    qt6.qtbase
    yaml-cpp
    libarchive
    zlib
  ];

  # The Wine-hosted test rig is not needed to build or install the driver;
  # BUILD_MANAGER defaults to the panel setting and pulls in the panel's
  # Installations tab (whose backend is pipeasio-manage from this same build).
  cmakeFlags = [
    "-DBUILD_SETTINGS_PANEL=ON"
    "-DBUILD_MANAGER=ON"
    "-DBUILD_TESTS=OFF"
  ];

  meta = {
    description = "PipeWire-native ASIO driver for Wine/Proton, with its Qt manager";
    homepage = "https://github.com/M0n7y5/pipeasio";
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
    mainProgram = "pipeasio-register";
  };
})
