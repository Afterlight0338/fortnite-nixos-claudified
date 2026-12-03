# Easy Anti-Cheat Linux v2 boot for NixOS: CachyOS's prebuilt, CachyOS-signed EAC kernel,
# its signed nvidia-open modules, and NVIDIA userspace at the exact version those modules need.
# kernel.nix + kernel-config are from github:nonetrix/nix-cachyos-kernel-eac (GPL-2.0) at 74372b6.
# All three CachyOS packages must be the same pkgver (they are built together as one split package).
{
  lib,
  pkgs,
  stdenvNoCC,
  fetchurl,
  zstd,
  kmod,
}:
let
  mirror = "https://mirror.cachyos.org/repo/x86_64/cachyos";
  pkgver = "7.3.5";
  pkgrel = "2";

  kernel = import ./kernel.nix {
    inherit lib stdenvNoCC fetchurl zstd kmod;
    sources.kernel = {
      pkgname = "linux-cachyos-eac";
      inherit pkgver pkgrel;
      modDirVersion = "${pkgver}-${pkgrel}-cachyos-eac";
      url = "${mirror}/linux-cachyos-eac-${pkgver}-${pkgrel}-x86_64.pkg.tar.zst";
      hash = "sha256-i5PoJSXsbmdX1rHY+yLGG0cJ+7YjmuqZEX6d+ZIHi/k=";
    };
  };

  # Arch package unpacked verbatim (only usr/), signatures untouched.
  unpack =
    name: url: hash:
    stdenvNoCC.mkDerivation {
      inherit name;
      src = fetchurl { inherit url hash; };
      nativeBuildInputs = [ zstd ];
      dontConfigure = true;
      dontBuild = true;
      dontFixup = true;
      unpackPhase = ''tar --zstd -xf "$src"'';
      # Empty per-module .ko.cer: nixpkgs' module aggregator concatenates them (kmodigest)
      installPhase = ''
        mkdir -p $out && cp -a usr/lib $out/
        for m in $out/lib/modules/*/extramodules/*.ko.zst; do touch "''${m%.zst}.cer"; done
      '';
    };

  # lib/modules/<ver>/extramodules/nvidia*.ko.zst, signed at CachyOS build time
  nvidiaModules = unpack "linux-cachyos-eac-nvidia-open-${pkgver}-${pkgrel}"
    "${mirror}/linux-cachyos-eac-nvidia-open-${pkgver}-${pkgrel}-x86_64.pkg.tar.zst"
    "sha256-HiU8372EjQTFLmm78gefNkCI6oF5v3FtxU/+POnTZb4=";

  # Userspace only: nixpkgs builds kernel modules in passthru (.open/.mod), never in the main
  # derivation, so `.open` is swapped for the signed prebuilt modules above.
  nvidia =
    (pkgs.linuxPackages.nvidiaPackages.mkDriver {
      version = "620.73.04";
      sha256_64bit = "sha256-tfLi1dqENbMlOTBAFbib9+si/grsjNaQW3puip+bjxs=";
      openSha256 = lib.fakeHash; # never fetched, .open is replaced; non-null so firmware gets extracted
      settingsSha256 = "sha256-Wrv0F7Eo9X/0Xv5DclI9aIe3FcRtbu9okQJuWBjL8es=";
      persistencedSha256 = "sha256-QOndl1q7veD5aB6AfEe0/K2QHR8+ftLsei/aQrUCN3Q=";
    }).overrideAttrs
      (old: {
        passthru = old.passthru // {
          open = nvidiaModules;
        };
      });

  signingKey = stdenvNoCC.mkDerivation {
    name = "cachyos-eac-signing-key-1-2";
    src = fetchurl {
      url = "${mirror}/cachyos-eac-signing-key-1-2-any.pkg.tar.zst";
      hash = "sha256-qnr47+0KwggYoPxCMiFQckI3arqzJJusQVJN3ztLxI0=";
    };
    nativeBuildInputs = [ zstd ];
    unpackPhase = ''tar --zstd -xf "$src"'';
    installPhase = "install -Dm644 usr/share/cachyos-eac/cachyos-eac-ca.crt $out/cachyos-eac-ca.crt";
  };
in
{
  inherit kernel nvidia nvidiaModules signingKey;
  linuxPackages = lib.makeExtensible (self: {
    inherit kernel;
    inherit (pkgs) stdenv;
    kernelAtLeast = lib.versionAtLeast kernel.version;
    kernelOlder = lib.versionOlder kernel.version;
    # Only so hardware.nix's default (nvidiaPackages.stable) evaluates; eac.nix overrides the package
    inherit (pkgs.linuxPackages) nvidiaPackages;
  });
}
