{
  lib,
  stdenv,
  cmake,
  ninja,
  pkg-config,
  makeWrapper,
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
# so the driver builds against it. Wine resolves the driver's Unix half only in
# its own lib/wine or in WINEDLLPATH, so registration is not enough on its own:
# pipeasio-register derives WINEDLLPATH=<this package>/lib/wine and prints the
# value a launcher has to set, and pipeasio-manage records it per target
# (Steam/Faugus/Bottles launch options, or a launch wrapper for a plain prefix).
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
    makeWrapper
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

  # The manager's install path downloads the official Arch prebuilt and copies
  # its unixlib into the prefix. That .so links libpipewire-0.3.so.0 with no
  # RPATH, which resolves on Arch but not on NixOS (no global library path), so
  # Wine's dlopen fails with a misleading "set WINEDLLPATH" error even when
  # WINEDLLPATH is already correct. Pointing LD_LIBRARY_PATH at this store's
  # libpipewire lets that prebuilt pass the manager's install-time runtime check
  # (probe). cleanEnvironment keeps LD_LIBRARY_PATH (it only strips it under an
  # AppImage APPDIR), so it survives into the Wine child.
  #
  # This covers pipeasio-manage's own install/check step, NOT a later DAW
  # launch: the launch wrapper the manager writes for a plain prefix execs the
  # configured runner with only WINEPREFIX/WINEDLLPATH, so nothing here is
  # inherited then. Launch the DAW through a runner that sets
  # LD_LIBRARY_PATH=${lib.getLib pipewire}/lib itself (a two-line wine wrapper),
  # or the prebuilt unixlib will fail to load. Sources rebuilt by this
  # derivation carry the RPATH and need neither.
  qtWrapperArgs = [
    "--prefix LD_LIBRARY_PATH : ${lib.getLib pipewire}/lib"
  ];

  # pipeasio-register finds the driver by scanning a distro-oriented list of
  # install roots (/usr/lib/wine, /opt/wine-*/lib/wine, ...), none of which
  # exist here, so an unwrapped run fails with "install not found". Baking in
  # this package's own prefix as the *default* makes the bare command work;
  # --set-default keeps it overridable, so PIPEASIO_PREFIX can still be set for
  # a hand-built install. register derives WINEDLLPATH from whatever it finds.
  # LD_LIBRARY_PATH is added for the same prebuilt-unixlib reason as above, in
  # case register is pointed at an official release tree instead of this one.
  postFixup = ''
    wrapProgram $out/bin/pipeasio-register \
      --set-default PIPEASIO_PREFIX "$out" \
      --prefix LD_LIBRARY_PATH : ${lib.getLib pipewire}/lib
  '';

  meta = {
    description = "PipeWire-native ASIO driver for Wine/Proton, with its Qt manager";
    homepage = "https://github.com/M0n7y5/pipeasio";
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
    mainProgram = "pipeasio-register";
  };
})
