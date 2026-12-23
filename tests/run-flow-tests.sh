#!/usr/bin/env bash
# Runs installer.ps1 with PowerShell 7 (pwsh) against fake adb/fastboot (tests/fake).
# Nothing touches a real phone. Needs: pwsh, python3, unzip.
#
#   tests/run-flow-tests.sh OFFICIAL_DIR TWRP_IMG
#     OFFICIAL_DIR  checkout of Android4Lumia950/installer at 5c215fd (branch cityman-temp)
#     TWRP_IMG      twrp-cityman-a16.img
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(dirname "$HERE")
OFFICIAL=${1:?official installer dir}
TWRP=${2:?twrp-cityman-a16.img}
T=$(mktemp -d "${TMPDIR:-/tmp}/cityman-installer-test.XXXXXX")
PASS=0; FAIL=0

# Official installer copy with CRLF shell scripts (as a Windows git checkout may give).
mkdir -p "$T/official"
ln -s "$OFFICIAL/DATA" "$T/official/DATA"; ln -s "$OFFICIAL/ui" "$T/official/ui"
sed 's/$/\r/' "$OFFICIAL/partition.sh" > "$T/official/partition.sh"
sed 's/$/\r/' "$OFFICIAL/provision.sh" > "$T/official/provision.sh"

# Small fake ROM zip and its SHA256SUMS.
mkdir -p "$T/rom"
ROM="$T/rom/lineage-23.2-20261030-UNOFFICIAL-cityman.zip"
python3 -I - "$ROM" <<'PY'
import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr('META-INF/com/android/metadata', 'ota-type=BLOCK\npost-sdk-level=36\npre-device=cityman,talkman,angler\n')
    z.writestr('META-INF/com/google/android/update-binary', 'fake')
    z.writestr('boot.img', b'ANDROID!' + os.urandom(3 * 4096 - 8))
PY
(cd "$T/rom" && sha256sum "$(basename "$ROM")" > SHA256SUMS)
TWRP_SHA=$(sha256sum "$TWRP" | cut -c1-64)
OFF_TWRP_SHA=$(sha256sum "$OFFICIAL/DATA/twrp.img" | cut -c1-64)
MODEM_SHA=$(sha256sum "$OFFICIAL/DATA/modem.img" | cut -c1-64)
ROM_SHA=$(sha256sum "$ROM" | cut -c1-64)
LK_SHA=$(sha256sum "$REPO/lk/emmc_appsboot.mbn" | cut -c1-64)

# run NAME INITIAL_STATE STDIN [installer args...]
run() {
    local name=$1 state=$2 input=$3; shift 3
    export FAKE_STATE="$T/$name"; export FAKE_ROM="$ROM"
    mkdir -p "$FAKE_STATE"; echo "$state" > "$FAKE_STATE/state"
    local defaults=()
    case " $* " in *" -Twrp "*) ;; *) defaults+=(-Twrp "$TWRP") ;; esac
    case " $* " in *" -Rom "*) ;; *) defaults+=(-Rom "$ROM") ;; esac
    printf '%b' "$input" | pwsh -NoProfile -File "$REPO/installer.ps1" -NoElevate \
        -AdbPath "$HERE/fake/adb" -FastbootPath "$HERE/fake/fastboot" \
        "${defaults[@]}" "$@" > "$FAKE_STATE/out.txt" 2>&1
    echo $? > "$FAKE_STATE/rc"
}
check() {  # check NAME DESCRIPTION COMMAND...
    local name=$1 desc=$2; shift 2
    if ( cd "$T/$name" && eval "$*" ) >/dev/null 2>&1; then PASS=$((PASS + 1)); echo "  ok   $name: $desc"
    else FAIL=$((FAIL + 1)); echo "  FAIL $name: $desc"; fi
}

echo "work dir: $T"

# 1. Full install from Windows (phone already rebooted into LK after EFIESP).
mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"
echo original-bcd > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
run full msd '\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full 'exit code 0' '[ "$(cat rc)" = 0 ]'
check full 'BCD replaced by the official one' 'cmp -s "$OFFICIAL/DATA/BCD" "$T/efiesp/EFI/Microsoft/BOOT/BCD"'
check full 'LK (with the menu), Stage2, bootshim, developermenu, ui copied' 'cmp -s "$REPO/lk/emmc_appsboot.mbn" "$T/efiesp/emmc_appsboot.mbn" && cmp -s "$OFFICIAL/DATA/Stage2.efi" "$T/efiesp/Stage2.efi" && cmp -s "$OFFICIAL/DATA/bootshim.efi" "$T/efiesp/Windows/System32/BOOT/bootshim.efi" && cmp -s "$OFFICIAL/DATA/developermenu.efi" "$T/efiesp/Windows/System32/BOOT/developermenu.efi" && [ -f "$T/efiesp/Windows/System32/BOOT/ui/boot.ums.waiting.bmpx" ]'
check full 'original BCD backed up' 'grep -q original-bcd "$REPO"/backups/cityman-*/EFIESP/EFI/Microsoft/BOOT/BCD'
check full '15 provisioning partitions pulled + SHA256SUMS' '[ "$(ls "$REPO"/backups/cityman-*/provisioned/*.bin | wc -l)" = 15 ] && ls "$REPO"/backups/cityman-*/provisioned/SHA256SUMS'
check full 'fixed partition.sh (LF) was run' '[ -f partitioned ]'
check full 'official TWRP booted first, then A16 TWRP' 'grep -c "fastboot boot" calls.log | grep -qx 2 && grep -q "fastboot boot .*DATA/twrp.img" calls.log'
check full 'recovery = A16 TWRP, modem = official modem.img' 'grep -qx "recovery $TWRP_SHA" flashed && grep -qx "modem $MODEM_SHA" flashed'
check full 'provision.sh run' '[ -f provisioned ]'
check full 'format data, wipe cache, wipe dalvik' 'diff <(printf "format data\nwipe cache\nwipe dalvik\n") wiped'
check full 'ROM sideloaded after retrying twrp sideload' '[ "$(cat installed)" = "sideload $ROM_SHA" ] && [ "$(cat n-sideload)" = 2 ]'
check full 'rebooted at the end' '[ "$(cat state)" = off ]'
check full 'LK in aboot checked against the new LK' 'grep -q "helper.sh check-android $LK_SHA" calls.log'
rm -rf "$REPO/backups"

# 2. Full install where LK is missing from aboot after partition.sh.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo x > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
FAKE_LK_BAD=1 run full-lk msd '\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-lk 'exit code 0' '[ "$(cat rc)" = 0 ]'
check full-lk 'LK copied again with put-lk' '[ -f lk-fixed ] && grep -q "put-lk /tmp/emmc_appsboot.mbn $LK_SHA" calls.log && cmp -s remote/emmc_appsboot.mbn "$REPO/lk/emmc_appsboot.mbn"'
rm -rf "$REPO/backups"

# 3. Full install, user does not type ERASE: nothing erased.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo x > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
FAKE_LK_BAD= run full-stop msd '\nYES\nno\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-stop 'exit code 1' '[ "$(cat rc)" = 1 ]'
check full-stop 'partition.sh not run' '[ ! -f partitioned ]'
check full-stop 'backup done before asking' '[ "$(ls "$REPO"/backups/cityman-*/provisioned/*.bin | wc -l)" = 15 ]'
rm -rf "$REPO/backups"

# 4. Clean install from Android.
run clean device 'ERASE\n' -Mode Clean
check clean 'exit code 0' '[ "$(cat rc)" = 0 ]'
check clean 'only the A16 TWRP booted, nothing flashed' '[ "$(cat booted-image)" = "$TWRP_SHA" ] && [ ! -f flashed ] && [ ! -f partitioned ]'
check clean 'format data, wipe cache, wipe dalvik' 'diff <(printf "format data\nwipe cache\nwipe dalvik\n") wiped'
check clean 'ROM sideloaded, rebooted' '[ "$(cat installed)" = "sideload $ROM_SHA" ] && [ "$(cat state)" = off ]'
check clean 'official LK in aboot replaced by the new one' '[ "$(cat lk-written)" = "$LK_SHA" ] && cmp -s remote/emmc_appsboot.mbn "$REPO/lk/emmc_appsboot.mbn"'

# 5. Clean install, user does not confirm: no wipe, no sideload.
run clean-stop device 'nope\n' -Mode Clean
check clean-stop 'exit code 1, no wipe, no sideload, LK untouched' '[ "$(cat rc)" = 1 ] && [ ! -f wiped ] && [ ! -f installed ] && [ ! -f lk-written ]'

# 6. Update (phone on LineageOS 23.2): no wipe.
run update device '' -Mode Update
check update 'exit code 0' '[ "$(cat rc)" = 0 ]'
check update 'no wipe' '[ ! -f wiped ]'
check update 'ROM sideloaded, rebooted' '[ "$(cat installed)" = "sideload $ROM_SHA" ] && [ "$(cat state)" = off ]'
check update 'official LK replaced by the new one before the sideload' '[ "$(cat lk-written)" = "$LK_SHA" ] && awk "/helper.sh put-lk/{p=1} /adb sideload/{exit !p}" calls.log'

# 6b. Update with the new LK already in aboot: not written again.
FAKE_LK_SHA=$LK_SHA run update-lk-same device '' -Mode Update
check update-lk-same 'exit code 0, LK not written' '[ "$(cat rc)" = 0 ] && [ ! -f lk-written ] && grep -q "helper.sh lk-sha" calls.log && grep -q "already this one" out.txt'

# 6c. Update with -KeepLk: the LK is not even read.
run update-keeplk device '' -Mode Update -KeepLk
check update-keeplk 'exit code 0, LK not read nor written' '[ "$(cat rc)" = 0 ] && ! grep -q "helper.sh lk-sha" calls.log && [ ! -f lk-written ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'

# 7. Update over LineageOS 18.1: asks, user refuses.
FAKE_INSTALLED='sdk=30 lineage=18.1 device=talkman' run update-other device 'no\n' -Mode Update
check update-other 'exit code 1, no sideload' '[ "$(cat rc)" = 1 ] && [ ! -f installed ]'
check update-other 'message about LineageOS 23.2' 'grep -q "not the LineageOS 23.2 cityman build" out.txt'

# 8. Update starting from fastboot.
run update-fb fastboot '' -Mode Update
check update-fb 'exit code 0 from fastboot' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'

# 9. Wrong ROM checksum: stops before touching the phone.
run bad-rom device '' -Mode Update -RomSha256 0000000000000000000000000000000000000000000000000000000000000000
check bad-rom 'exit code 1, phone untouched' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log'
check bad-rom 'clear message' 'grep -q "does not match its checksum" out.txt'

# 10. Wrong TWRP image (the official one): stops before touching the phone.
run bad-twrp device '' -Mode Update -Twrp "$OFFICIAL/DATA/twrp.img"
check bad-twrp 'exit code 1, phone untouched' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log'
check bad-twrp 'clear message' 'grep -q "not the expected file" out.txt'

# 11. boot partition differs after the sideload: error, no reboot.
FAKE_BOOT_BAD=1 run bad-boot device '' -Mode Update
check bad-boot 'exit code 1, not rebooted' '[ "$(cat rc)" = 1 ] && [ "$(cat state)" = recovery ]'
check bad-boot 'clear message' 'grep -q "does not match boot.img" out.txt'

# 12. ROM for another device.
python3 -I - "$T/other.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr('META-INF/com/android/metadata', 'post-sdk-level=36\npre-device=talkman\n')
    z.writestr('META-INF/com/google/android/update-binary', 'fake')
    z.writestr('boot.img', b'ANDROID!')
PY
run other-dev device '' -Mode Update -Rom "$T/other.zip" -RomSha256 "$(sha256sum "$T/other.zip" | cut -c1-64)"
check other-dev 'exit code 1, message' '[ "$(cat rc)" = 1 ] && grep -q "not for the Lumia 950 XL" out.txt'

# 13. Full install resumed after partitioning (phone in LK).
run resume-modem fastboot '' -Mode Full -Resume Modem -OfficialDir "$T/official"
check resume-modem 'exit code 0, no EFIESP step, no partition.sh' '[ "$(cat rc)" = 0 ] && [ ! -f partitioned ] && ! grep -q "Developer Menu, boot shim" out.txt'
check resume-modem 'recovery + modem written, provisioned, wiped, installed' 'grep -qx "modem $MODEM_SHA" flashed && [ -f provisioned ] && [ -f wiped ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
rm -rf "$REPO/backups"

# 14. Full install resumed after EFIESP, phone found in Android-less TWRP state.
run resume-part fastboot 'ERASE\n' -Mode Full -Resume Partition -OfficialDir "$T/official"
check resume-part 'exit code 0, partitioned without EFIESP step' '[ "$(cat rc)" = 0 ] && [ -f partitioned ] && ! grep -q "Developer Menu, boot shim" out.txt'
rm -rf "$REPO/backups"

# 15. -Resume outside Full mode is refused.
run resume-bad device '' -Mode Update -Resume Modem
check resume-bad 'exit code 1, phone untouched' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log'

# 16. Full install where adb loses the connection to the official TWRP once.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo x > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
FAKE_HELPER_DROP=1 run full-drop msd '\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-drop 'exit code 0 after reconnecting' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
check full-drop 'first command in TWRP retried' '[ "$(grep -c "helper.sh check-soc" calls.log)" = 3 ] && grep -q "Reconnecting and trying again" out.txt'
check full-drop 'TWRP interface waited for before check-windows' 'awk "/twrp print/{o=1} /check-windows/{exit !o}" calls.log'
rm -rf "$REPO/backups"

# 17. Full install where the connection never comes back: stops, nothing erased, says how to resume.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo x > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
FAKE_HELPER_DROP=99 run full-nodev msd '\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-nodev 'exit code 1, partition.sh not run' '[ "$(cat rc)" = 1 ] && [ ! -f partitioned ]'
check full-nodev 'message: nothing erased, how to resume' 'grep -q "Nothing was erased" out.txt && grep -q "Resume Partition" out.txt'
rm -rf "$REPO/backups"

# Fake GApps zip.
GAPPS="$T/gapps/NikGapps-core-arm64-16-fake.zip"
mkdir -p "$T/gapps"
python3 -I - "$GAPPS" <<'PY2'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr('META-INF/com/google/android/update-binary', 'fake')
    z.writestr('AppSet/Core/GmsCore.zip', b'fake')
PY2
GAPPS_SHA=$(sha256sum "$GAPPS" | cut -c1-64)

# 18. Update over a system with GApps, no GApps zip: stops before writing anything.
FAKE_INSTALLED='sdk=36 lineage=23.2 device=cityman gapps=yes' run update-gapps-missing device '' -Mode Update
check update-gapps-missing 'exit code 1, no sideload' '[ "$(cat rc)" = 1 ] && [ ! -f installed ]'
check update-gapps-missing 'message about GApps' 'grep -q "has Google apps (GApps)" out.txt && grep -q "gapps" out.txt'

# 19. Update over a system with GApps, GApps zip given: ROM then GApps.
FAKE_INSTALLED='sdk=36 lineage=23.2 device=cityman gapps=yes' run update-gapps device '' -Mode Update -Gapps "$GAPPS"
check update-gapps 'exit code 0' '[ "$(cat rc)" = 0 ]'
check update-gapps 'ROM then GApps sideloaded, rebooted' 'diff <(printf "sideload %s\nsideload %s\n" $ROM_SHA $GAPPS_SHA) installed && [ "$(cat state)" = off ]'
check update-gapps 'GApps result read from its own log lines' 'grep -q "helper.sh sideload-result 1" calls.log'

# 20. -NoGapps: update anyway, with a warning.
FAKE_INSTALLED='sdk=36 lineage=23.2 device=cityman gapps=yes' run update-nogapps device '' -Mode Update -NoGapps
check update-nogapps 'exit code 0, ROM only, warning' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ] && grep -q "NoGapps was given" out.txt'

# 21. Clean install with GApps.
run clean-gapps device 'ERASE\n' -Mode Clean -Gapps "$GAPPS"
check clean-gapps 'exit code 0, ROM then GApps' '[ "$(cat rc)" = 0 ] && diff <(printf "sideload %s\nsideload %s\n" $ROM_SHA $GAPPS_SHA) installed'

# 22. Phone in a boot loop (seen on adb only now and then): sent to the bootloader, updated.
run update-loop looping '' -Mode Update -Gapps "$GAPPS"
check update-loop 'exit code 0, ROM and GApps installed' '[ "$(cat rc)" = 0 ] && diff <(printf "sideload %s\nsideload %s\n" $ROM_SHA $GAPPS_SHA) installed'

# 23. A ROM zip given as GApps is refused before touching the phone.
run gapps-is-rom device '' -Mode Update -Gapps "$ROM"
check gapps-is-rom 'exit code 1, phone untouched' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log && grep -q "looks like a ROM" out.txt'

# 28. Confirmation typed in lower case: asked again in capitals, then the install goes on.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo x > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
run full-lower msd '\nyes\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-lower 'exit code 0 after YES in capitals' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
rm -rf "$REPO/backups"

# 29. Full install on a phone that already has LK on EFIESP: warns, stops unless FULL is typed.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo lk-bcd > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
echo old-lk > "$T/efiesp/emmc_appsboot.mbn"
run full-haslk msd '\nYES\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-haslk 'exit code 1, EFIESP untouched, phone untouched' '[ "$(cat rc)" = 1 ] && grep -q lk-bcd "$T/efiesp/EFI/Microsoft/BOOT/BCD" && ! grep -qE "fastboot (boot|flash)|adb (reboot|shell|push)" calls.log'
check full-haslk 'says to choose Clean or Update' 'grep -q "already has LK" out.txt && grep -q "choose Clean or Update" out.txt'
run full-haslk-go msd '\nFULL\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check full-haslk-go 'FULL typed: full install goes on' '[ "$(cat rc)" = 0 ] && [ -f partitioned ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
rm -rf "$REPO/backups"

# 30. -Resume Modem with the phone still in TWRP after partition.sh (older installer
# stopped at the partition check): layout and LK checked, LK copied again, then on.
FAKE_LK_BAD=1 run resume-twrp recovery '' -Mode Full -Resume Modem -OfficialDir "$T/official"
check resume-twrp 'exit code 0, installed' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
check resume-twrp 'layout and LK checked in TWRP before rebooting, LK copied again' 'awk "/helper.sh check-android [0-9a-f]{64}/{c=1} /adb reboot bootloader/{exit !c}" calls.log && [ -f lk-fixed ]'
rm -rf "$REPO/backups"

# 24-25. adb and fastboot found next to the installer, not on PATH (copy of the
# installer in its own folder, PATH with only the commands the fakes need).
BARE="$T/bare-path"; mkdir -p "$BARE"
for c in bash env cat cp mkdir basename sha256sum cut unzip head wc grep sleep touch rm dotnet; do
    ln -sf "$(command -v $c)" "$BARE/$c"
done
INST="$T/inst"; mkdir -p "$INST/platform-tools"
cp "$REPO/installer.ps1" "$REPO/checksums.sha256" "$INST/"; cp -r "$REPO/device" "$REPO/lk" "$INST/"
PWSH=$(command -v pwsh)
run_bare() {  # run_bare NAME STATE [installer args...]
    local name=$1 state=$2; shift 2
    export FAKE_STATE="$T/$name"; export FAKE_ROM="$ROM"
    mkdir -p "$FAKE_STATE"; echo "$state" > "$FAKE_STATE/state"
    PATH="$BARE" "$PWSH" -NoProfile -File "$INST/installer.ps1" -NoElevate -Twrp "$TWRP" -Rom "$ROM" "$@" \
        < /dev/null > "$FAKE_STATE/out.txt" 2>&1
    echo $? > "$FAKE_STATE/rc"
}
run_bare tools-missing device -Mode Update
check tools-missing 'exit code 1, phone untouched, says where to put platform-tools' '[ "$(cat rc)" = 1 ] && [ ! -f calls.log ] && grep -q "extract the platform-tools folder next to installer.bat" out.txt'
ln -s "$HERE/fake/adb" "$INST/platform-tools/adb"; ln -s "$HERE/fake/common.sh" "$INST/platform-tools/common.sh"; ln -s "$HERE/fake/fastboot" "$INST/platform-tools/fastboot"
run_bare tools-local device -Mode Update
check tools-local 'exit code 0 with platform-tools next to the installer' '[ "$(cat rc)" = 0 ] && grep -q "adb: $INST/platform-tools/adb" out.txt && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
rm -rf "$INST"

# 26. TWRP never accepts commands (takes 3 minutes): stops with what adb said and the TWRP log.
FAKE_ORS_DOWN=1 run ors-down device '' -Mode Update
check ors-down 'exit code 1, no sideload' '[ "$(cat rc)" = 1 ] && [ ! -f installed ]'
check ors-down 'progress shows what adb says' 'grep -q "Still waiting for TWRP to accept commands (adb said: TWRP does not appear to be running" out.txt'
check ors-down 'error with last answer, adb devices and recovery.log' 'grep -q "did not start within 3 minutes (last adb answer:" out.txt && grep -q "adb devices: 0a1b2c3d" out.txt && grep -q "recovery.log: I:fake recovery.log tail" out.txt'

# 27. Same during a resumed full install: says how to resume.
FAKE_ORS_DOWN=1 run ors-down-full fastboot '' -Mode Full -Resume Modem -OfficialDir "$T/official"
check ors-down-full 'exit code 1, resume hint' '[ "$(cat rc)" = 1 ] && grep -q "installer.bat -Mode Full -Resume Modem" out.txt'
rm -rf "$REPO/backups"

# 31. Another phone connected during a full install: never touched, no question asked.
rm -rf "$T/efiesp"; mkdir -p "$T/efiesp/EFI/Microsoft/BOOT" "$T/efiesp/Windows/System32/BOOT"; echo x > "$T/efiesp/EFI/Microsoft/BOOT/BCD"
FAKE_OTHERS='7c6d5e4f=device=207 5a5a5a5=fastboot=0' run multi-full msd '\nYES\nERASE\n' -Mode Full -EfiEsp "$T/efiesp" -OfficialDir "$T/official"
check multi-full 'exit code 0, installed' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ]'
check multi-full 'the others are listed and not touched, every command names the phone' 'grep -q "7c6d5e4f is another phone" out.txt && grep -q "5a5a5a5 is another phone" out.txt && [ ! -e others-touched ] && [ ! -e serials.log ]'
check multi-full 'the ERASE question names the phone' 'grep -q "Phone 0a1b2c3d: these Windows partitions will be DELETED" out.txt'
rm -rf "$REPO/backups"

# 32. Two phones of the same model: asks which one.
FAKE_OTHERS='7c6d5e4f=device=207' run multi-ask device '2\nERASE\n' -Mode Clean
check multi-ask 'the chosen one (2) is installed, the other is not touched' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ] && [ ! -e others-touched ] && [ ! -e serials.log ] && grep -q "1) 7c6d5e4f  in Android, Lumia 950 XL" out.txt && grep -q "ALL data on the phone 0a1b2c3d" out.txt'
FAKE_OTHERS='7c6d5e4f=fastboot=207' run multi-none fastboot '\n' -Mode Clean
check multi-none 'no choice: stops, nothing sent to either' '[ "$(cat rc)" = 1 ] && [ ! -e others-touched ] && ! grep -qE "fastboot (boot|flash)|reboot" calls.log'

# 33. -Serial: no question. Of another model: refused.
FAKE_OTHERS='7c6d5e4f=device=207' run multi-serial device '' -Mode Update -Serial 0a1b2c3d
check multi-serial 'no question, only that phone' '[ "$(cat rc)" = 0 ] && ! grep -q "More than one phone" out.txt && [ ! -e others-touched ] && [ ! -e serials.log ]'
FAKE_OTHERS='77aa77aa=device=251' run multi-serial-950 device '' -Mode Update -Serial 77aa77aa
check multi-serial-950 'a Lumia 950 given with -Serial is refused' '[ "$(cat rc)" = 1 ] && [ ! -e others-touched ] && grep -q "77aa77aa is not a Lumia 950 XL" out.txt'

# 34. Phones of another model and the same phone on adb over Wi-Fi: no question.
FAKE_OTHERS='77aa77aa=device=251 192.168.1.59:5555=device=207' run multi-models device '' -Mode Update
check multi-models 'left alone without asking' '[ "$(cat rc)" = 0 ] && ! grep -q "More than one phone" out.txt && [ ! -e others-touched ] && grep -q "77aa77aa is not a Lumia 950 XL (Lumia 950): it is not touched" out.txt'

rm -rf "$REPO/work" "$REPO/logs"
echo "passed: $PASS, failed: $FAIL (outputs in $T)"
[ $FAIL -eq 0 ]
