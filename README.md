<!-- banner:start -->
> [!CAUTION]
> **This entire document was written by Claude Opus 5.5.** I did not check every byte of it, and
> I am **not responsible for anything in here that turns out to be wrong.** Some of it probably is.
>
> **This is documentation of what was done on one machine, not a guide.** It touches Secure Boot
> keys, UEFI boot entries and the kernel. If you copy any of it and brick your boot, get locked out
> of your firmware, or get your Epic account flagged, that is on you. Not me, not Claude, you.
>
> Read the code yourself. Check every command, hash and path. Better yet, do the shi yourself and
> treat this as a map, not a manual. **You have been warned.**
<!-- banner:end -->

# Fortnite on NixOS (Easy Anti-Cheat Linux v2): how it was done on one machine

Epic released Fortnite for Linux on 2026-12-02, through the new official Linux Epic Games Launcher,
running the Windows game on Proton with **Easy Anti-Cheat (EAC) Linux v2**. EAC v2 only allows a
match when the whole boot chain is locked down and signed by a key Epic trusts. NixOS has no such
key, so out of the box it fails.

This repository documents how one NixOS machine got past that: it boots **CachyOS's prebuilt,
CachyOS-signed EAC kernel and signed NVIDIA driver, unmodified, as a NixOS specialisation**, through
CachyOS's signed systemd-boot. It also documents the fixes the Epic launcher itself needed on NixOS.

Written 2026-12-03. Everything below was measured on that machine, or is marked as not verified.
The files are published as a record of the setup, not as a supported package.

> **Status at the time of writing:**
> * CachyOS (installed alongside, as the reference): EAC accepted it, full matches were played.
> * NixOS with this setup: the EAC service installed and ran, Fortnite reached the lobby, EAC did
>   not kick. **A full match on NixOS in DirectX 12 mode had not been confirmed.**
> * One machine. Other firmware, GPUs and boot setups were never tried.

## -2. Changelog

Newest first. Small wording fixes are not listed.

**2026-12-03**

* First version.

## -1. What?

The goal was Fortnite on NixOS without Windows. Epic's supported list does not include NixOS, and
NixOS kernels are either unsigned or signed with the owner's own key, which EAC rejects. The
approach taken was to not build a kernel at all: take a kernel Epic already accepts, byte for byte,
and make NixOS boot it.

## 0. Risks involved in this setup

These are the parts of the setup that can go wrong, as observed or understood on this machine.

* **Secure Boot keys.** A certificate (the CachyOS EAC CA) was appended to the firmware's `db`. A
  mistake there can leave a machine that boots nothing. The enrolled keys were exported before and
  after, and diffed.
* **UEFI boot entry.** One NVRAM boot entry was created. This Acer's firmware is known to be touchy
  about NVRAM changes, and the owner accepted that risk explicitly.
* **The NixOS entry only passes EAC through CachyOS's signed systemd-boot.** Started from GRUB, or
  from anything signed with the owner's key, the same kernel boots fine but EAC refuses, because a
  non-trusted key is in the measured boot chain.
* **Anything that re-signs the kernel breaks it.** The kernel image has to carry *only* CachyOS's
  signature. sbctl hooks, lanzaboote, or a boot script that signs every kernel would silently break
  EAC (section 6.4).
* **Only signed kernel modules load** in the EAC boot (`module.sig_enforce=1`). Out-of-tree modules
  CachyOS didn't build and sign (on this machine: a laptop fan driver and v4l2loopback) are absent
  in that boot.
* **Account risk.** Nothing here touches the game, EAC, or its files, only which kernel is booted.
  NixOS is still an unsupported distro, and nothing is known about how Epic treats that.
* **Pinned versions.** The kernel, the NVIDIA kernel modules and the NVIDIA userspace have to match
  exactly. CachyOS updates mean bumping all of them together (section 9).

## 1. Summary of the setup

1. EAC v2 requires Secure Boot, TPM 2.0, IOMMU, kernel lockdown, BPF LSM, signed kernel, signed
   modules, and a kernel signed by a key on Epic's list. CachyOS ships that as `linux-cachyos-eac`
   (+ `linux-cachyos-eac-nvidia-open` + a CachyOS-signed systemd-boot).
2. The **CachyOS EAC CA** was appended to the UEFI `db`, CachyOS's signed systemd-boot was placed on
   the ESP, and **one** firmware boot entry was created for it.
3. On NixOS, a **specialisation** uses CachyOS's prebuilt kernel package *unpacked as-is* (no
   rebuild, no re-sign), its signed nvidia-open modules, NVIDIA userspace at the matching version,
   and the EAC kernel parameters.
4. That CachyOS-signed systemd-boot reads NixOS's own `loader/entries`, so an `eac-boot` command
   only sets `BootNext` + a one-shot entry and reboots into `NixOS (eac)`.
5. The Epic launcher AppImage runs in `steam-run` **with the host `/tmp`** (otherwise EAC's
   installer failed with `203`) and a few extra libraries.
6. In Fortnite, **Rendering Mode: DirectX 12** was used. "Performance" mode hung this RTX 3050
   (NVIDIA `Xid 109`).

## 2. What EAC Linux v2 checks

From Epic's announcement and the CachyOS wiki
([wiki.cachyos.org/configuration/easy_anti_cheat](https://wiki.cachyos.org/configuration/easy_anti_cheat/)):

| Requirement | How it was met on this machine |
| :--- | :--- |
| Secure Boot on | Already on with the owner's sbctl keys, CachyOS EAC CA **appended** to `db` |
| Kernel signed by a key Epic trusts | CachyOS-signed `linux-cachyos-eac`, used unmodified |
| Whole boot chain uses such keys | CachyOS-signed systemd-boot, started from its own firmware entry |
| Kernel lockdown | `lockdown=integrity` |
| LSMs incl. lockdown, integrity, BPF | `lsm=landlock,lockdown,yama,integrity,bpf` |
| Only signed modules | `module.sig_enforce=1`, NVIDIA = CachyOS's signed `nvidia-open` build |
| IOMMU on | `iommu.passthrough=0 intel_iommu=on` (AMD IOMMU is on by default) |
| No kexec | `sysctl.kernel.kexec_load_disabled=1` |
| TPM 2.0 | Present (firmware TPM) |

EAC v2 has no Epic kernel module. It is a systemd service (`easyanticheat_eos`, version 0.1.7 at the
time) that the game's EAC bootstrapper installs on first launch, via `pkexec`.

Measured in the NixOS EAC boot:

```
$ cat /sys/kernel/security/lockdown
none [integrity] confidentiality
$ uname -r
7.3.5-2-cachyos-eac
```

## 3. The machine

| | |
| :--- | :--- |
| Laptop | Acer Nitro V 15 (ANV15-41) |
| CPU / iGPU | AMD Ryzen 5 7535HS, Radeon 680M |
| dGPU | NVIDIA GeForce RTX 3050 6GB Laptop (open kernel module; CachyOS's signed build is Turing+ only) |
| OS | NixOS 26.11, Hyprland 0.57.1 (Wayland) |
| Daily boot | owner-signed GRUB (sbctl keys), CachyOS kernel from a flake |
| EAC kernel | `linux-cachyos-eac` 7.3.5-2, `linux-cachyos-eac-nvidia-open` 7.3.5-2 |
| NVIDIA userspace | 620.73.04 (matches the signed modules) |
| Proton | GE-Proton10-34 (picked by the launcher) |

## 4. Why plain NixOS failed

* NixOS has **no key on Epic's list**. A kernel signed with the owner's sbctl/lanzaboote key passes
  Secure Boot but not EAC.
* NixOS builds the NVIDIA module out-of-tree and unsigned. With `module.sig_enforce=1` it doesn't
  load, and without that parameter EAC refuses.
* CachyOS's EAC kernel can't be rebuilt locally: its value is CachyOS's signature, and a rebuild
  loses it.

Before this setup existed, the launcher on plain NixOS failed at EAC service installation (code
`203`, see 7.2) and never reached a match.

So the kernel had to be CachyOS's binary. The rest of NixOS (userspace, desktop, home) stayed as it
was.

## 5. Stage A: CachyOS EAC boot (how this was validated first)

Before touching NixOS, CachyOS was installed into its own btrfs subvolume (`@cachyos`, plain KDE),
and the EAC boot was set up there, following the CachyOS wiki. That showed EAC accepts this
hardware with CachyOS's key. CachyOS (or a distro Epic supports) is the supported route. Everything
after this section is not.

What the wiki's setup does, roughly:

1. `cachyos-eac-signing-key` provides `/usr/share/cachyos-eac/cachyos-eac-ca.crt`.
2. The CA is appended to `db`, keeping the existing keys:
   `sbctl enroll-keys --append --partial db --custom --ignore-immutable`
3. Packages: `linux-cachyos-eac`, `linux-cachyos-eac-nvidia-open`, `systemd-boot-cachyos-signed`.
4. The EAC kernel boots through the CachyOS-signed systemd-boot, from its own firmware entry.
5. In the EAC boot, `sudo eac-status` checks everything.

**CachyOS's own `eac-setup` script was not used on this machine**, because it runs `grub-install`
and overwrites `loader/loader.conf`, which would have broken this machine's boot setup. A
hand-written script did the same steps without those two: [`reference/cachyos-eac.sh`](reference/cachyos-eac.sh).
**It is machine-specific (paths, UUIDs, disk names, backup hash lists) and is included only to show
the steps.** Around each step it checks the result: keys diffed before/after so `PK`/`KEK` are
untouched and `db` = old `db` + one cert, NVRAM diffed so exactly one entry was added and
`BootOrder` is unchanged, the entry created with `efibootmgr --create-only`.

Result on CachyOS: `sudo eac-status` all OK (one WARN: the AMD iGPU bypasses the IOMMU, the kernel
default, EAC didn't care), Fortnite matches played.

> **Without CachyOS installed:** what the NixOS side actually used from Stage A is three things: the
> CachyOS EAC CA in `db`, the CachyOS-signed `systemd-bootx64.efi` (from the
> `systemd-boot-cachyos-signed` package) at `EFI/cachyos-eac/systemd-bootx64.efi` on the ESP, and one
> firmware entry pointing at it. Setting those up without a CachyOS install **was never tested**.

## 6. Stage B: Fortnite on NixOS (the specialisation)

### 6.1 Files

| File | What |
| :--- | :--- |
| [`nix/pkgs/cachyos-eac/default.nix`](nix/pkgs/cachyos-eac/default.nix) | Fetches the three CachyOS packages + the CA, builds NVIDIA userspace at 620.73.04 |
| [`nix/pkgs/cachyos-eac/kernel.nix`](nix/pkgs/cachyos-eac/kernel.nix) | Wraps the prebuilt signed kernel in the shape NixOS expects (from [nonetrix/nix-cachyos-kernel-eac](https://github.com/nonetrix/nix-cachyos-kernel-eac), GPL-2.0) |
| [`nix/pkgs/cachyos-eac/kernel-config`](nix/pkgs/cachyos-eac/kernel-config) | The kernel's own config, extracted from the signed image (NixOS reads it at evaluation time) |
| [`nix/eac.nix`](nix/eac.nix) | The `eac` specialisation + the `eac-boot` command |

These are copies of the files from this machine's flake, unchanged. Paths and labels in them
(`/boot` as the ESP, the firmware entry label `CachyOS EAC`) are this machine's.

### 6.2 How it works

**Kernel (`kernel.nix`).** The Arch package is unpacked verbatim. The `bzImage` and every module keep
CachyOS's signatures. The only addition is `depmod` output (`modules.dep` etc.), which the Arch
package leaves to pacman and NixOS's initrd builder needs. No signed file is touched.
`kernel.override` throws if `kernelPatches` are passed, because a patched kernel would be a rebuilt,
unsigned one.

**NVIDIA (`default.nix`).** nixpkgs builds NVIDIA kernel modules in `passthru` (`.open`), never in the
main derivation. So the userspace driver is built normally at **exactly** the version the signed
modules were built for (620.73.04 for 7.3.5-2), and `.open` is replaced with CachyOS's signed
`nvidia*.ko.zst`. A version mismatch would mean no GPU.

**Specialisation (`eac.nix`).**
* `boot.kernelPackages`, `boot.extraModulePackages` and `hardware.nvidia.package` are forced to the
  CachyOS ones, with `boot.kernelPatches = [ ]`.
* EAC kernel parameters and `security.lsm` as in section 2.
* `systemd.tmpfiles` creates `/usr/local/bin` and `/usr/lib/systemd/system/sockets.target.d`,
  because Epic's EAC installer puts `easyanticheat_eos` and its units there. NixOS's systemd does
  search `/usr/lib/systemd/system`. The binary is dynamically linked against
  `/lib64/ld-linux-x86-64.so.2` and ran through **nix-ld**, which was already enabled on this machine.

**Booting it (`eac-boot`).** The CachyOS-signed systemd-boot on the ESP reads the same
`loader/entries/` directory NixOS writes, so the `NixOS (eac)` entry is already there and nothing is
copied. `eac-boot`:
1. finds the `eac` specialisation's entry in `loader/entries/nixos-*.conf`,
2. verifies that the kernel it points to is signed by the CachyOS EAC CA (`sbverify`),
3. writes systemd-boot's `LoaderEntryOneShot` and `LoaderConfigTimeoutOneShot` EFI variables
   directly (`bootctl` refuses when the running system was started by GRUB),
4. sets `BootNext` to the "CachyOS EAC" firmware entry, checks it stuck, and reboots.

If a step fails it undoes the others. The next normal reboot returns to the usual bootloader.

### 6.3 How it was wired into the flake

```nix
# overlay (a plain import: callPackage's override wrapper would shadow kernel.override)
final: prev: {
  cachyos-eac = import ./pkgs/cachyos-eac {
    inherit (final) lib pkgs stdenvNoCC fetchurl zstd kmod;
  };
}
```

`eac.nix` is imported from the host configuration. nix-ld and unfree packages (NVIDIA) were already
enabled there. After `nixos-rebuild boot`, `eac-boot` reboots into the specialisation.

### 6.4 Keeping signing hooks off it

This machine signs its own kernels on the ESP with a custom boot script. That script had to skip
the EAC kernel:

```bash
# the eac specialisation's kernel must keep CachyOS's signature only
sbverify --cert ${pkgs.cachyos-eac.signingKey}/cachyos-eac-ca.crt "$kernel" >/dev/null 2>&1 && continue
```

and the GRUB menu generator skips the entry titled `NixOS (eac)` (started from GRUB it would boot,
but EAC would refuse). **Lanzaboote** wraps kernels into its own signed stub, so it is very likely
incompatible with this as it stands. Not tested.

## 7. The Epic Games Launcher on NixOS

The launcher is an AppImage. Two problems came up, both handled by [`launcher/epic-games`](launcher/epic-games):

**7.1 Missing libraries.** Started directly (or with `appimage-run`) it died with:

```
EpicGamesLauncher: error while loading shared libraries: libgpg-error.so.0: cannot open shared object file
```

The wrapper runs it in `steam-run` with `libgpg-error`, `libgcrypt`, `e2fsprogs` and `gmp` added to
`LD_LIBRARY_PATH`.

**7.2 `Easy Anti-Cheat service installation failed with 203`.** nixpkgs' `steam-run` uses a
**private `/tmp`** by default (`privateTmp = true` in the steam package). EAC's setup unpacked itself
to `/tmp/EasyAntiCheat_EOS_Setup.XXXXXX/` *inside* that sandbox, then started it with
`systemd-run`, which runs *outside* it, where that file doesn't exist:

```
run-p5066-i12975.service: Unable to locate executable '/tmp/EasyAntiCheat_EOS_Setup.8XKBrS/EasyAntiCheat_EOS_Setup': No such file or directory
run-p5066-i12975.service: Failed at step EXEC spawning ...: No such file or directory
```

`203` is systemd's `EXEC` failure code. The change that fixed it on this machine was a steam-run
that shares the host `/tmp`:

```nix
(steam.override { privateTmp = false; }).run
```

After that, the setup ran, asked for the password through `pkexec`, and installed the service:

```
pkexec: ... [COMMAND=/tmp/EasyAntiCheat_EOS_Setup.5Ed1tg/EasyAntiCheat_EOS_Setup install prod-fn]
easyanticheat_eos: [EAC] [Service] [Info] Running service, version 0.1.7.
```

The wrapper uses the newest `~/Downloads/EpicGamesLauncher-x86_64-*.AppImage`, extracts it once per
version, and builds packages with `nix-build '<nixpkgs>'`, so it relies on `NIX_PATH` being set.
[`launcher/epic-games-launcher.desktop`](launcher/epic-games-launcher.desktop) is the app menu
entry used here, which also registers the `com.epicgames.launcher://` link handler.

Also seen, not fixed, harmless so far: the launcher's WebKit UI sometimes logged segfaults in
`libnvidia-eglcore` (`SkiaGPUWorker`). The launcher kept working.

## 8. Fortnite settings

**Rendering Mode: DirectX 12, not "Performance".** On this RTX 3050 6GB, Performance mode (D3D12 at
the `ES3_1` feature level) hung the GPU, reproducibly, on both CachyOS and NixOS:

```
NVRM: Xid (PCI:0000:01:00): 109, pid=..., name=GameThread, channel 0x00000021, errorString CTX SWITCH TIMEOUT
```

followed by Unreal's `GameThread timed out waiting for RenderThread`. DirectX 12 (full) fixed it on
CachyOS. DirectX 11 was not available: the Linux build ignores it
(`Ignoring PreferredRHI dx11, which is not used`).

The setting lives in the launcher's Proton prefix:
`~/.local/share/com.epicgames.eglv2/compat/compatdata/Fortnite/pfx/drive_c/users/steamuser/AppData/Local/FortniteGame/Saved/Config/WindowsClient/GameUserSettings.ini`

```ini
[D3DRHIPreference]
PreferredRHI=dx12
PreferredFeatureLevel=sm6
```

(`PreferredFeatureLevel=es31` is Performance mode.)

A hung game was closed by stopping the whole Proton prefix, instead of killing processes (a hard
kill of a game once took Hyprland down with it on this machine):

```bash
P=~/.local/share/com.epicgames.eglv2/compat
WINEPREFIX=$P/compatdata/Fortnite/pfx $P/runtime/GE-Proton10-34/files/bin/wineserver -k
```

## 9. What an EAC kernel update involves

All three CachyOS packages (`linux-cachyos-eac`, `linux-cachyos-eac-nvidia-open`, and the CA) come
from the same build, so they move together. On this setup that means:

1. new `pkgver` / `pkgrel` in `nix/pkgs/cachyos-eac/default.nix`,
2. new hashes for the kernel and nvidia-open packages (a wrong hash just fails the build),
3. if CachyOS moved NVIDIA to a new version, a matching `mkDriver` version + hashes,
4. possibly a fresh `kernel-config` extracted from the new image (`scripts/extract-ikconfig`),
5. `nixos-rebuild boot`, then `eac-boot`.

The CachyOS-side `eac-boot` ([`reference/eac-boot-cachyos`](reference/eac-boot-cachyos)) refuses with
`ESP kernel is stale` after a CachyOS kernel update, so a stale copy on the ESP is noticed.

## 10. What removing it would involve

* Dropping `eac.nix` from the imports and rebuilding removes the specialisation and `eac-boot`.
* The "CachyOS EAC" firmware entry: `efibootmgr --delete-bootnum --bootnum XXXX`.
* The CachyOS EAC CA in `db`: restoring the pre-change key backup with sbctl. Not done on this
  machine.
* EAC's own files: `/usr/local/bin/easyanticheat_eos`, `/usr/lib/systemd/system/easyanticheat_eos.*`,
  `/usr/lib/systemd/system/sockets.target.d/easyanticheat_eos.conf`.

## 11. Errors seen, and what was behind them here

| Symptom | Cause on this machine |
| :--- | :--- |
| `libgpg-error.so.0: cannot open shared object file` | AppImage started directly, without the extra libraries (7.1) |
| `Easy Anti-Cheat service installation failed with 203` | `steam-run`'s private `/tmp` (7.2) |
| Fortnite freezes, `Xid 109 CTX SWITCH TIMEOUT` in `journalctl -k` | Performance mode (8) |
| `eac-boot: ... is not CachyOS-signed` | (guard in `eac-boot`) something re-signed the kernel on the ESP (6.4) |
| `eac-boot: no loader entry for ...` | (guard) no `nixos-rebuild boot` since adding the specialisation |
| `eac-boot: firmware entry 'CachyOS EAC' missing` | (guard) Stage A step 4 missing or a different label |
| EAC refuses after booting from GRUB | Only the CachyOS-signed systemd-boot path passes (0) |
| A module missing in the EAC boot | Unsigned/out-of-tree, expected with `module.sig_enforce=1` |

## 12. Not verified

* A full Fortnite match on NixOS in DirectX 12 mode (lobby only at the time of writing; CachyOS did
  play matches).
* The signed systemd-boot + firmware entry set up without a CachyOS install.
* Anything with lanzaboote, Intel CPUs, AMD dGPUs, or other NVIDIA cards.
* Whether Epic keeps accepting the CachyOS key long-term.

## 13. Credits and license

* [CachyOS](https://cachyos.org) for `linux-cachyos-eac`, the signed NVIDIA modules, the signed
  systemd-boot and the [EAC wiki page](https://wiki.cachyos.org/configuration/easy_anti_cheat/).
* [nonetrix/nix-cachyos-kernel-eac](https://github.com/nonetrix/nix-cachyos-kernel-eac) for the idea
  and `kernel.nix` (no NVIDIA there; that part was added here).
* An r/linux_gaming post "Fortnite running on NixOS", whose author used openSUSE's signed kernel, for
  showing it could be done.

`nix/pkgs/cachyos-eac/kernel.nix` and `kernel-config` are GPL-2.0, see
[`LICENSE-GPL-2.0`](LICENSE-GPL-2.0). Everything else is MIT, see [`LICENSE`](LICENSE). Provided
as is, without warranty of any kind (both licenses say so too).
Fortnite, Epic Games and Easy Anti-Cheat are trademarks of Epic Games. Not affiliated with Epic or
CachyOS.
