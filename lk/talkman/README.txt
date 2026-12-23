emmc_appsboot.mbn: LK (lk1st) for the Lumia 950 (talkman) with the bootloader menu on
screen.

Built from lk2nd, branch talkman of https://github.com/giannoccarol/lk2nd-cityman
(commit bbbe30bb, on top of the Lumia 950 XL branch; both start from
Android4Lumia950/lk2nd 80dcd678), project lk1st-msm8992,
LK2ND_BUNDLE_DTB=msm8992-msft-talkman.dtb, LK2ND_DISPLAY=duke_wqhd_dualdsi_cmd.

Tested on an RM-1104 on 2026-12-23: lk2nd.img (same code, in this folder) in RAM, then
emmc_appsboot.mbn in aboot. The menu, fastboot and the start of TWRP and Android work. On a
normal boot the logo of the UEFI stays on the screen until the boot animation. On another
Lumia 950 do the same: put the official LK on EFIESP (-OfficialLk), start lk2nd.img with
"fastboot boot", and write emmc_appsboot.mbn to aboot only if the menu shows up
(-Mode Update -PrepareOnly).

Do not mix it with ../emmc_appsboot.mbn, which is for the Lumia 950 XL.
