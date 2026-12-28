# OpenCode Desktop (Rune native desktop app) from the upstream .deb release.
#
# Upstream stopped shipping Electron for a Rust desktop client in v2.6.0.
# The .deb installs a single ELF binary plus its i18n data, icons and .desktop
# entries; this package only unpacks it, re-points the ELF interpreter at the
# store glibc and installs the desktop files into $out/share.
#
# Version and hash live in nix/desktop-versions.json, separate from
# nix/versions.json (which the nightly bump workflow rewrites for the CLI and
# the OpenChamber web server). Desktop releases move on their own cadence.
{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  patchelf,
  makeWrapper,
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
  libglvnd,
  libnotify,
  libpng,
  libsecret,
  libxcb,
  libxkbcommon,
  libxshmfence,
  mesa,
  noto-fonts-cjk-sans,
  nspr,
  nss,
  pango,
  ripgrep,
  systemd,
  vulkan-loader,
  wayland,
  writableTmpDirAsHomeHook,
  zlib,
  versionsFile ? ../../nix/desktop-versions.json,
}:

let
  versions = builtins.fromJSON (builtins.readFile versionsFile);
  desktop = versions.opencodeDesktop;

  # The bundled CEF 156 browser engine (libcef.so + helper) dlopens Chromium's
  # usual GTK/NSS/X11/GBM/ALSA libraries; without them the helper exits 127.
  runtimeLibs = [
    alsa-lib
    at-spi2-atk
    atk
    cairo
    cups
    dbus
    expat
    fontconfig.lib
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
    nspr
    nss
    pango
    systemd
    vulkan-loader
    wayland
    zlib
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "opencode-desktop";
  inherit (desktop) version;

  src = fetchurl {
    inherit (desktop) url hash;
  };

  nativeBuildInputs = [
    dpkg
    patchelf
    makeWrapper
  ];

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb -x "$src" .
    runHook postUnpack
  '';
  dontConfigure = true;
  dontBuild = true;
  # Stripping rewrites the Rune binary's own bytes; leave it untouched apart
  # from patchelf's ELF header edits.
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    # The executable name must stay "opencode": Rune resolves its i18n catalog
    # at <exe_dir>/../share/<exe_name>/i18n and its bundled CLI at
    # <exe_dir>/../share/opencode/opencode-cli relative to current_exe().
    install -Dm755 usr/bin/opencode "$out/bin/opencode"
    patchelf "$out/bin/opencode" \
      --set-interpreter "${stdenv.cc.libc}/lib/ld-linux-x86-64.so.2" \
      --set-rpath "${stdenv.cc.libc}/lib"

    mkdir -p "$out/share"
    cp -r usr/share/opencode "$out/share/opencode"
    cp -r usr/share/icons "$out/share/icons"
    # The bundled opencode-cli is spawned directly by Rune's background
    # service; its upstream /lib64/ld-linux-x86-64.so.2 does not exist on NixOS.
    patchelf "$out/share/opencode/opencode-cli" \
      --set-interpreter "${stdenv.cc.libc}/lib/ld-linux-x86-64.so.2" \
      --set-rpath "${stdenv.cc.libc}/lib"

    # Rune dlopens Wayland/X11 and Vulkan/EGL at startup rather than linking
    # them directly; without these on LD_LIBRARY_PATH the window system and
    # GPU adapter are both invisible and the app aborts before opening a window.
    # NixOS installs fonts under $XDG_DATA_DIRS/fonts; nix develop can
    # override XDG_DATA_DIRS and hide them, so pin a CJK font dir and the
    # system font data dir explicitly, along with the NixOS fontconfig file.
    makeWrapper "$out/bin/opencode" "$out/bin/opencode-desktop" \
      --prefix PATH : "${lib.makeBinPath [ ripgrep ]}" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}" \
      --prefix XDG_DATA_DIRS : "${noto-fonts-cjk-sans}/share:/run/current-system/sw/share:${mesa}/share:/run/opengl-driver/share" \
      --set FONTCONFIG_FILE "/etc/fonts/fonts.conf" \
      --set OPENCODE_DISABLE_AUTOUPDATE 1
    for f in usr/share/applications/*.desktop; do
      substituteInPlace "$f" --replace-fail /usr/bin/opencode "$out/bin/opencode-desktop"
      install -Dm644 "$f" "$out/share/applications/$(basename "$f")"
    done

    runHook postInstall
  '';

  doInstallCheck = true;
  # --version writes to $HOME/.local/share/opencode/log.
  nativeInstallCheckInputs = [ writableTmpDirAsHomeHook ];
  installCheckPhase = ''
    runHook preInstallCheck
    export TMPDIR="$(mktemp -d)"
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    got="$("$out/bin/opencode-desktop" --version)"
    want="opencode-rune ${finalAttrs.version}"
    if [[ "$got" != "$want"* ]]; then
      echo "opencode-desktop --version returned '$got', expected '$want'" >&2
      exit 1
    fi
    cli="$("$out/share/opencode/opencode-cli" --version)"
    if [ "$cli" != "opencode v${finalAttrs.version}" ]; then
      echo "bundled opencode-cli --version returned '$cli', expected 'opencode v${finalAttrs.version}'" >&2
      exit 1
    fi
    [ -f "$out/share/opencode/i18n/ja.txt" ]
    runHook postInstallCheck
  '';

  meta = {
    description = "OpenCode Desktop (Rune native GUI)";
    homepage = "https://opencode.ai/";
    license = lib.licenses.mit;
    mainProgram = "opencode-desktop";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
