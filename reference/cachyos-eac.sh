#!/usr/bin/env bash
# ============================================================================================
# REFERENCE ONLY. DO NOT RUN THIS AS-IS.
# This is the exact script that ran on ONE machine (Acer Nitro V 15 ANV15-41) on 2026-12-03.
# Paths, UUIDs, the disk (/dev/nvme1n1), the backup hash lists and the "GRUB is sacred" checks are
# all specific to that machine and will stop (or worse) anywhere else. It writes UEFI db and
# creates an NVRAM boot entry. Read it, understand every line, write your own.
# ============================================================================================
# Phase B: Easy Anti-Cheat Linux v2 boot for CachyOS in @cachyos (Fortnite).
# Run FROM the normal CachyOS boot (not the EAC one), in a real terminal:
#   sudo bash /mnt/nixos-home/afterlight/my-nix-setup/.boot-rework/cachyos-eac.sh --setup
#
# Does by hand what /usr/bin/eac-setup does, minus the parts that break this machine:
#   no grub-install (GRUB binary is sacred), no grub-mkconfig, no loader.conf (NixOS owns it).
# Steps: pre-checks + backups, ESP automount at /efi, tools, append CachyOS EAC CA to db,
#   EAC kernel + CachyOS-signed systemd-boot, copy to ESP + loader entry, ONE NVRAM entry
#   (--create-only, BootOrder untouched), eac-boot command + launcher, post-checks.
# Every step checks first, so a rerun after a stop is safe.
set -Eeuo pipefail

D=/mnt/nixos-home/afterlight/my-nix-setup/.boot-rework
B=/mnt/nixos-home/afterlight/boot-backups/2026-10-19
BK=/mnt/nixos-home/afterlight/boot-backups/2026-12-03-eac
LOG="$D/cachyos-eac.log"
ESP=/efi
ESP_UUID=DE92-24FF
P3_UUID=e738c6a3-e33d-42f1-8d88-197204bbc442
EAC_CA=/usr/share/cachyos-eac/cachyos-eac-ca.crt
EAC_REQ="lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 intel_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1"
LABEL="CachyOS EAC"
SDBOOT=/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed
DB_CERT=/var/lib/sbctl/keys/db/db.pem
P3=/run/eac-setup-p3

[ "${1:-}" = --setup ] || { sed -n '2,12p' "$0"; exit 1; }
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
[ -t 0 ] || { echo "run in a real terminal"; exit 1; }
exec > >(tee "$LOG") 2>&1
trap 'echo; echo "STOPPED at line $LINENO. Nothing after this point was done. Paste this output to Claude."' ERR
fail() { echo "FAIL: $*"; echo "STOPPED. Paste this output to Claude."; exit 1; }
step() { echo; echo "== $*"; }
ok() { echo "OK: $*"; }

nvram() { efibootmgr | grep -v -e '^BootCurrent' -e UsbWwid -e '^BootNext'; }
grub_esp_check() { sed "s#  /boot/#  $ESP/#" "$B/grub-binaries.sha256" | sha256sum -c; }
grubdir_hashes() { (cd "$P3/@/boot" && find grub -type f -exec sha256sum {} + | sort -k2); }
only_cachyos_signed() {
    sbverify --cert "$EAC_CA" "$1" >/dev/null 2>&1 &&
        [ "$(sbverify --list "$1" 2>/dev/null | grep -c '^signature')" -eq 1 ]
}
export_keys() {  # sorted sha256 of each enrolled cert, per variable
    local t; t=$(mktemp -d)
    sbctl --disable-landlock --quiet export-enrolled-keys --dir "$t/k" >/dev/null
    for v in PK KEK DB; do
        (cd "$t/k/$v" && sha256sum -- *.der | cut -d' ' -f1 | sort | sed "s/^/$v /")
    done
    mkdir -p "$BK/keys-$1" && cp -r "$t/k/." "$BK/keys-$1/"
    rm -rf "$t"
}
eac_bootnum() { efibootmgr | sed -nE "s/^Boot([0-9A-F]{4})\*? $LABEL(\s.*)?$/\1/p" | head -n1; }

step "Pre-checks"
[[ "$(uname -r)" != *-cachyos-eac ]] || fail "run this from the normal CachyOS boot, not the EAC one"
grep -q 'subvol=@cachyos' /proc/cmdline || fail "not booted into @cachyos"
[ "$(tail -c +5 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c | od -An -tu1 | tr -d ' ')" = 1 ] || fail "Secure Boot is off"
sbst=$(sbctl status 2>&1 || true); grep -q "Setup Mode:.*Disabled" <<< "$sbst" || fail "firmware is in Setup Mode"
[ "$(cat /sys/class/tpm/tpm0/tpm_version_major)" = 2 ] && [ -d /sys/class/tpm/tpm0/pcr-sha256 ] || fail "TPM 2.0 / SHA-256 bank missing"
[ -e /sys/firmware/acpi/tables/IVRS ] || fail "IOMMU (IVRS) missing"
for f in /var/lib/sbctl/keys/KEK/KEK.key /var/lib/sbctl/keys/KEK/KEK.pem /var/lib/sbctl/keys/db/db.key "$DB_CERT"; do
    [ -s "$f" ] || fail "sbctl key missing: $f"
done
[ -s "$B/grub-binaries.sha256" ] && [ -s "$D/cachyos-grubdir-before.sha256" ] || fail "backup hash lists missing"
for p in grub refind limine os-prober; do pacman -Q "$p" >/dev/null 2>&1 && fail "$p is installed, it must not be"; done
[ "$(systemctl is-enabled systemd-boot-update.service 2>/dev/null || true)" = masked ] || fail "systemd-boot-update.service is not masked"
mkdir -p "$BK" && chmod 700 "$BK"
ok "machine state as expected"

step "@/boot/grub unchanged since the CachyOS install (read-only mount of p3)"
mkdir -p "$P3"
mountpoint -q "$P3" || mount -o ro,subvolid=5 "UUID=$P3_UUID" "$P3"
grubdir_hashes | diff "$D/cachyos-grubdir-before.sha256" - || fail "@/boot/grub changed"
ok "GRUB dir unchanged"

step "ESP automount at $ESP (fstab: noauto, automount, idle unmount, root-only)"
if ! grep -q "^UUID=$ESP_UUID" /etc/fstab; then
    cp /etc/fstab "$BK/fstab.before"
    printf '\n# cachyos-eac.sh: shared ESP (NixOS owns it). Automount only, for the EAC kernel copies.\nUUID=%s  %s  vfat  noauto,x-systemd.automount,x-systemd.idle-timeout=60,umask=0077,nofail  0 0\n' \
        "$ESP_UUID" "$ESP" >> /etc/fstab
fi
mkdir -p "$ESP"
systemctl daemon-reload
systemctl start efi.automount
ls "$ESP/EFI" >/dev/null
[ "$(findmnt -no UUID -t vfat "$ESP")" = "$ESP_UUID" ] || fail "$ESP is not the ESP"
[ "$(bootctl --print-esp-path 2>/dev/null)" = "$ESP" ] || fail "bootctl does not find the ESP at $ESP (CachyOS update hooks would skip it)"
grub_esp_check || fail "GRUB binaries changed?!"
ok "ESP at $ESP, GRUB binaries match the 2026-10-19 hashes"

step "Tools + CachyOS EAC CA package"
pacman -S --needed --noconfirm efibootmgr tpm2-tools sbsigntools cachyos-eac-signing-key
[ -s "$EAC_CA" ] && [ -f /etc/initcpio/post/sbctl ] || fail "cachyos-eac-signing-key did not install its files"
# First run's dumps are the true originals: keep them as orig-* before a rerun overwrites them
for f in efibootmgr-before.txt efibootmgr-v-before.txt keys-before.txt keys-before; do
    if [ -e "$BK/$f" ] && [ ! -e "$BK/orig-$f" ]; then cp -a "$BK/$f" "$BK/orig-$f"; fi
done
nvram > "$BK/efibootmgr-before.txt"
efibootmgr -v > "$BK/efibootmgr-v-before.txt"
cp "$BK/efibootmgr-before.txt" "$D/cachyos-eac-efibootmgr-before.txt"
cat "$BK/efibootmgr-before.txt"
ok "NVRAM dumped to $BK"

step "Append CachyOS EAC CA to db"
ca_hash=$(openssl x509 -in "$EAC_CA" -outform DER | sha256sum | cut -d' ' -f1)
export_keys before > "$BK/keys-before.txt"
grep -q '^PK ' "$BK/keys-before.txt" && grep -q '^KEK ' "$BK/keys-before.txt" && grep -q '^DB ' "$BK/keys-before.txt" || fail "could not read enrolled keys"
if grep -qx "DB $ca_hash" "$BK/keys-before.txt"; then
    ok "CachyOS EAC CA already enrolled"
else
    sbctl enroll-keys --append --partial db --custom --ignore-immutable || fail "firmware refused the db change (nothing else touched)"
    export_keys after > "$BK/keys-after.txt"
    diff <(grep -v '^DB ' "$BK/keys-before.txt") <(grep -v '^DB ' "$BK/keys-after.txt") || fail "PK/KEK changed?!"
    diff <( (grep '^DB ' "$BK/keys-before.txt"; echo "DB $ca_hash") | sort) <(grep '^DB ' "$BK/keys-after.txt" | sort) ||
        fail "db is not exactly old db + CachyOS EAC CA"
    ok "db = old db + CachyOS EAC CA, PK/KEK unchanged"
fi

step "EAC kernel + CachyOS-signed systemd-boot"
pkgs=(linux-cachyos-eac systemd-boot-cachyos-signed cachyos-eac-grub-hook)
pacman -Qq linux-cachyos-nvidia-open >/dev/null 2>&1 && pkgs+=(linux-cachyos-eac-nvidia-open)
pacman -S --needed --noconfirm "${pkgs[@]}"
for f in /boot/vmlinuz-linux-cachyos-eac "$SDBOOT"; do
    only_cachyos_signed "$f" || fail "$f is not signed by CachyOS alone"
done
sbctl list-files 2>/dev/null | grep -q cachyos-eac && fail "an EAC file is in sbctl's database"
[ -s /boot/initramfs-linux-cachyos-eac.img ] || fail "EAC initramfs missing"
ok "EAC kernel $(ls /usr/lib/modules | grep eac) signed by CachyOS only"

step "Copy to ESP + loader entry"
KDIR="/$(cat /etc/machine-id)/linux-cachyos-eac"
need=$(du -kc /boot/vmlinuz-linux-cachyos-eac /boot/initramfs-linux-cachyos-eac.img "$SDBOOT" | tail -n1 | cut -f1)
free=$(df -k --output=avail "$ESP" | tail -n1)
[ "$free" -gt $((need + 51200)) ] || fail "ESP has $((free / 1024)) MiB free, need $((need / 1024)) + 50 MiB"
install -Dm644 /boot/vmlinuz-linux-cachyos-eac "$ESP$KDIR/vmlinuz"
install -Dm644 /boot/initramfs-linux-cachyos-eac.img "$ESP$KDIR/initramfs"
install -Dm644 "$SDBOOT" "$ESP/EFI/cachyos-eac/systemd-bootx64.efi"
only_cachyos_signed "$ESP$KDIR/vmlinuz" && only_cachyos_signed "$ESP/EFI/cachyos-eac/systemd-bootx64.efi" || fail "ESP copies not CachyOS-signed"
opts=()
for o in $(< /proc/cmdline); do
    case "${o%%=*}" in BOOT_IMAGE|initrd|lockdown|lsm|iommu.passthrough|intel_iommu|module.sig_enforce|sysctl.kernel.kexec_load_disabled) continue ;; esac
    opts+=("$o")
done
printf 'title   CachyOS (EAC)\nlinux   %s\ninitrd  %s\noptions %s %s\n' "$KDIR/vmlinuz" "$KDIR/initramfs" "${opts[*]}" "$EAC_REQ" \
    | install -Dm644 /dev/stdin "$ESP/loader/entries/cachyos-eac.conf"
cat "$ESP/loader/entries/cachyos-eac.conf"
ok "loader/loader.conf left alone (NixOS owns it), eac-boot sets one-shot entry + timeout"

step "Firmware boot entry (the ONE NVRAM entry, BootOrder untouched)"
if [ -z "$(eac_bootnum)" ]; then
    efibootmgr --quiet --create-only --disk /dev/nvme1n1 --part 1 --label "$LABEL" --loader '\EFI\cachyos-eac\systemd-bootx64.efi'
fi
num=$(eac_bootnum)
[ -n "$num" ] || fail "entry was not created"
nvram > "$BK/efibootmgr-after.txt"
cp "$BK/efibootmgr-after.txt" "$D/cachyos-eac-efibootmgr-after.txt"
efibootmgr -v > "$BK/efibootmgr-v-after.txt"
diff "$BK/efibootmgr-before.txt" "$BK/efibootmgr-after.txt" | tee "$BK/efibootmgr.diff" || true
removed=$(diff "$BK/efibootmgr-before.txt" "$BK/efibootmgr-after.txt" | grep -c '^<' || true)
added=$(diff "$BK/efibootmgr-before.txt" "$BK/efibootmgr-after.txt" | grep -c '^>' || true)
grep -q "^BootOrder" "$BK/efibootmgr-before.txt" && { [ "$(grep '^BootOrder' "$BK/efibootmgr-before.txt")" = "$(grep '^BootOrder' "$BK/efibootmgr-after.txt")" ] || fail "BootOrder changed"; }
if grep -q "^Boot$num" "$BK/efibootmgr-before.txt"; then
    [ "$removed" = 0 ] && [ "$added" = 0 ] || fail "NVRAM changed unexpectedly"
else
    [ "$removed" = 0 ] && [ "$added" = 1 ] || fail "NVRAM diff is not exactly one new entry"
fi
ok "Boot$num $LABEL, BootOrder unchanged"

step "eac-boot command + app menu launcher"
install -m755 "$D/eac-boot" /usr/local/bin/eac-boot
mkdir -p /usr/local/share/applications
cat > /usr/local/share/applications/cachyos-eac-boot.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Reboot into Easy Anti-Cheat
Comment=Restarts now into the EAC boot (Fortnite), save your work first
Exec=pkexec /usr/local/bin/eac-boot
Icon=system-reboot
Terminal=false
Categories=Game;
Keywords=eac;fortnite;anticheat;reboot;
EOF
ok "eac-boot + launcher installed"

step "Post-checks"
grub_esp_check || fail "GRUB binaries changed?!"
grubdir_hashes | diff "$D/cachyos-grubdir-before.sha256" - || fail "@/boot/grub changed"
umount "$P3" && rmdir "$P3"
[ "$(bootctl --print-esp-path 2>/dev/null)" = "$ESP" ] || fail "bootctl lost the ESP"
chown -R afterlight:afterlight "$D"/cachyos-eac-* 2>/dev/null || true
eac-status || true
echo
echo "ALL DONE. The [FAIL] lines about the running kernel above are expected (this is the normal boot)."
echo "Next: save your work, run  eac-boot  (or 'Reboot into Easy Anti-Cheat' in the menu),"
echo "then in the EAC boot run  sudo eac-status  and start Fortnite."
