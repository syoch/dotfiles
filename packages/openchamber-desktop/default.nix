# OpenChamber Desktop (Electron GUI) from the upstream .deb release.
#
# The desktop app bundles its own OpenChamber web UI and opencode-server, so it
# is independent of the packages/openchamber-prebuilt web server. Unpack the
# /opt/OpenChamber tree, re-point the bundled ELF interpreters at the store
# glibc and wrap the launcher with the Electron runtime libraries (the same
# approach nixpkgs uses for Electron apps).
#
# Version and hash live in nix/desktop-versions.json, separate from
# nix/versions.json (which the nightly bump workflow rewrites).
{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  patchelf,
  makeWrapper,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-atk,
  atk,
  cairo,
  cups,
  dbus,
  expat,
  fontconfig,
  freetype,
  glib,
  gsettings-desktop-schemas,
  gtk3,
  harfbuzz,
  libX11,
  libXcomposite,
  libXdamage,
  libXext,
  libXfixes,
  libXrandr,
  libXrender,
  libXtst,
  libdrm,
  libgbm,
  libnotify,
  libpng,
  libsecret,
  libxcb,
  libxkbcommon,
  libxshmfence,
  libglvnd,
  mesa,
  nss,
  nspr,
  noto-fonts-cjk-sans,
  pango,
  systemd,
  zlib,
  versionsFile ? ../../nix/desktop-versions.json,
}:

let
  versions = builtins.fromJSON (builtins.readFile versionsFile);
  desktop = versions.openchamberDesktop;

  runtimeLibs = [
    alsa-lib
    at-spi2-atk
    atk
    cairo
    cups
    dbus
    expat
    fontconfig
    freetype
    glib
    gtk3
    harfbuzz
    libX11
    libXcomposite
    libXdamage
    libXext
    libXfixes
    libXrandr
    libXrender
    libXtst
    libdrm
    libgbm
    libglvnd
    libnotify
    libpng
    libsecret
    libxcb
    libxkbcommon
    libxshmfence
    mesa
    nss
    nspr
    pango
    systemd
    zlib
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "openchamber-desktop";
  inherit (desktop) version;

  src = fetchurl {
    inherit (desktop) url hash;
  };

  nativeBuildInputs = [
    dpkg
    patchelf
    makeWrapper
    wrapGAppsHook3
  ];
  buildInputs = [
    glib
    gsettings-desktop-schemas
    gtk3
  ];
  dontWrapGApps = true;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb -x "$src" .
    runHook postUnpack
  '';
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/libexec/OpenChamber"
    # Do not use cp -a: the .deb ships files owned by root:root, which the
    # Nix build user cannot chmod (chrome-sandbox needs 4755 below).
    cp -r opt/OpenChamber/. "$out/libexec/OpenChamber/"

    for f in openchamber chrome-sandbox chrome_crashpad_handler \
      libvulkan.so.1 libffmpeg.so libvk_swiftshader.so; do
      patchelf "$out/libexec/OpenChamber/$f" \
        --set-rpath "${stdenv.cc.libc}/lib:$out/libexec/OpenChamber"
    done
    # Only the executables carry PT_INTERP; shared libraries do not.
    for f in openchamber chrome-sandbox chrome_crashpad_handler; do
      patchelf "$out/libexec/OpenChamber/$f" \
        --set-interpreter "${stdenv.cc.libc}/lib/ld-linux-x86-64.so.2"
    done
    # Nix store cannot hold setuid files; on NixOS Electron uses the
    # unprivileged user-namespace sandbox when CHROME_DEVEL_SANDBOX is unset.
    substituteInPlace usr/share/applications/openchamber.desktop \
      --replace-fail /opt/OpenChamber/openchamber "$out/bin/openchamber-desktop"
    install -Dm644 usr/share/applications/openchamber.desktop \
      "$out/share/applications/openchamber.desktop"
    install -Dm644 usr/share/icons/hicolor/512x512/apps/openchamber.png \
      "$out/share/icons/hicolor/512x512/apps/openchamber.png"

    gappsWrapperArgsHook
    # ANGLE dlopens libEGL.so.1 (libglvnd) at runtime; mesa alone only ships
    # libEGL_mesa.so.0. /run/opengl-driver/share exposes the host's ICDs.
    # Fonts live under $XDG_DATA_DIRS/fonts on NixOS; nix develop may override
    # XDG_DATA_DIRS, so pin a CJK font dir and NixOS's fontconfig file.
    makeWrapper "$out/libexec/OpenChamber/openchamber" "$out/bin/openchamber-desktop" \
      "''${gappsWrapperArgs[@]}" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}" \
      --prefix XDG_DATA_DIRS : "${noto-fonts-cjk-sans}/share:/run/current-system/sw/share:/run/opengl-driver/share" \
      --set FONTCONFIG_FILE "/etc/fonts/fonts.conf"

    runHook postInstall
  '';

  doInstallCheck = true;
  # The Electron app does not implement --version (it starts the GUI), so
  # check the wrapper, desktop entry and ELF interpreter statically.
  nativeInstallCheckInputs = [ patchelf ];
  installCheckPhase = ''
    runHook preInstallCheck
    [ -x "$out/bin/openchamber-desktop" ]
    [ -f "$out/libexec/OpenChamber/resources/app.asar" ]
    grep -qF "$out/bin/openchamber-desktop" "$out/share/applications/openchamber.desktop"
    interp="$(patchelf --print-interpreter "$out/libexec/OpenChamber/openchamber")"
    [ "$interp" = "${stdenv.cc.libc}/lib/ld-linux-x86-64.so.2" ] ||
      { echo "unexpected interpreter: $interp" >&2; exit 1; }
    runHook postInstallCheck
  '';

  meta = {
    description = "OpenChamber Desktop (Electron GUI)";
    homepage = "https://openchamber.dev/";
    license = lib.licenses.mit;
    mainProgram = "openchamber-desktop";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
