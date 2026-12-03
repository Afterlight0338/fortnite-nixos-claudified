{ lib, pkgs, ... }:

# Fortnite (Easy Anti-Cheat Linux v2) on NixOS: specialisation "eac" with CachyOS's signed EAC
# kernel + signed nvidia-open. Booted only through the CachyOS-signed systemd-boot that
# .boot-rework/cachyos-eac.sh put in EFI/cachyos-eac (CachyOS EAC CA already in db, firmware
# entry "CachyOS EAC"); that systemd-boot reads NixOS's own loader/entries, so `eac-boot`
# just points its one-shot entry at this specialisation. Booted from GRUB it works but EAC fails.
let
  eac = pkgs.cachyos-eac;

  eac-boot = pkgs.writeShellApplication {
    name = "eac-boot";
    runtimeInputs = with pkgs; [ coreutils gnugrep gnused efibootmgr e2fsprogs glibc.bin sbsigntool systemd ];
    text = ''
      # Reboot once into NixOS (eac). Same mechanism as CachyOS's eac-boot: BootNext -> CachyOS-signed
      # systemd-boot, plus its one-shot entry + timeout variables. A normal reboot goes back to GRUB.
      [ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
      ESP=/boot
      SDGUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
      VARS=/sys/firmware/efi/efivars
      die() { echo "eac-boot: $*" >&2; exit 1; }
      setvar() {
        local f="$VARS/$1-$SDGUID" t
        t=$(mktemp)
        { printf '\x07\x00\x00\x00'; printf '%s' "$2" | iconv -t UTF-16LE; printf '\x00\x00'; } > "$t"
        [ -e "$f" ] && chattr -i "$f" 2>/dev/null
        dd if="$t" of="$f" bs=4096 status=none
        rm -f "$t"
        [ "$(tail -c +5 "$f" | iconv -f UTF-16LE | tr -d '\0')" = "$2" ]
      }
      delvar() { local f="$VARS/$1-$SDGUID"; [ -e "$f" ] || return 0; chattr -i "$f" 2>/dev/null; rm -f "$f"; }

      [ -f "$ESP/EFI/cachyos-eac/systemd-bootx64.efi" ] || die "CachyOS-signed systemd-boot missing (run cachyos-eac.sh in CachyOS)"
      spec=$(readlink -f /nix/var/nix/profiles/system/specialisation/eac) || die "no eac specialisation in the boot profile"
      entry=$(grep -l "^options init=$spec/init " "$ESP"/loader/entries/nixos-*.conf | head -n1) \
        || die "no loader entry for $spec (run nixos-rebuild boot/switch)"
      kernel=$(sed -n 's/^linux *//p' "$entry")
      sbverify --cert ${eac.signingKey}/cachyos-eac-ca.crt "$ESP$kernel" >/dev/null 2>&1 \
        || die "$kernel is not CachyOS-signed (did boot-bridge sign it?)"
      num=$(efibootmgr | sed -nE 's/^Boot([0-9A-F]{4})\*? CachyOS EAC(\s.*)?$/\1/p' | head -n1)
      [ -n "$num" ] || die "firmware entry 'CachyOS EAC' missing"

      undo() { efibootmgr --quiet --delete-bootnext >/dev/null 2>&1 || true; delvar LoaderEntryOneShot; delvar LoaderConfigTimeoutOneShot; }
      setvar LoaderEntryOneShot "$(basename "$entry")" || { undo; die "could not set the one-shot entry"; }
      setvar LoaderConfigTimeoutOneShot 0 || { undo; die "could not set the one-shot timeout"; }
      efibootmgr --quiet --bootnext "$num" || { undo; die "could not set BootNext"; }
      efibootmgr | grep -qx "BootNext: $num" || { undo; die "BootNext did not stick"; }
      echo "Rebooting into NixOS (eac) via $(basename "$entry")..."
      systemctl reboot || { undo; die "reboot did not start"; }
    '';
  };
in
{
  specialisation.eac.configuration = {
    boot.kernelPackages = lib.mkForce eac.linuxPackages;
    boot.kernelPatches = lib.mkForce [ ];
    # Only signed modules load (module.sig_enforce), so linuwu-sense and v4l2loopback are dropped
    # (their modules-load lines fail harmlessly). nvidia comes from the signed CachyOS package.
    boot.extraModulePackages = lib.mkForce [ eac.nvidiaModules ];
    hardware.nvidia.package = lib.mkForce eac.nvidia;

    # EAC requirements, same set the CachyOS EAC entry uses (cachyos-eac.sh EAC_REQ)
    security.lsm = lib.mkForce [ "landlock" "lockdown" "yama" "integrity" "bpf" ];
    boot.kernelParams = [
      "lockdown=integrity"
      "iommu.passthrough=0"
      "intel_iommu=on"
      "module.sig_enforce=1"
      "sysctl.kernel.kexec_load_disabled=1"
    ];
    boot.kernel.sysctl."kernel.kexec_load_disabled" = 1;

    # Epic's EAC installer drops easyanticheat_eos in /usr/local/bin and its units in
    # /usr/lib/systemd/system (NixOS's systemd searches there). The binary runs via nix-ld.
    systemd.tmpfiles.rules = [
      "d /usr/local/bin 0755 root root -"
      "d /usr/lib/systemd/system/sockets.target.d 0755 root root -"
    ];
  };

  environment.systemPackages = [ eac-boot ];
}
