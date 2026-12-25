#!/usr/bin/env bash
# Lumia 950 (-Device talkman) and -PrepareOnly/-OfficialLk, with fake adb/fastboot.
# Works on a copy of the installer; nothing touches a real phone.
# Needs: pwsh, python3, unzip.
#
#   tests/run-talkman-tests.sh OFFICIAL_DIR OFFICIAL_TWRP TWRP_IMG
#   Full paths, or the links of the test copy point nowhere.
#     OFFICIAL_DIR   the official installer, commit be3ed232 (branch main). A checkout of
#                    cityman-temp works too: files that differ get their checksum in the
#                    copy only.
#     OFFICIAL_TWRP  DATA/twrp.img of the branch main (Lumia 950)
#     TWRP_IMG       twrp-talkman-a17.img
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
OFFICIAL=${1:?official installer dir}; OFF_TWRP=${2:?official Lumia 950 twrp.img}; TWRP=${3:?twrp-talkman-a17.img}
T=$(mktemp -d "${TMPDIR:-/tmp}/talkman-installer-test.XXXXXX")
PASS=0; FAIL=0
REPO="$T/installer"; mkdir -p "$REPO" "$T/official/DATA" "$T/rom"
cp -r "$HERE/../installer.ps1" "$HERE/../checksums.sha256" "$HERE/../device" "$HERE/../lk" "$REPO/"
sha() { sha256sum "$1" | cut -c1-64; }
for f in BCD bootshim.efi Stage2.efi developermenu.efi emmc_appsboot.mbn modem.img; do ln -s "$OFFICIAL/DATA/$f" "$T/official/DATA/$f"; done
ln -s "$OFF_TWRP" "$T/official/DATA/twrp.img"; ln -s "$OFFICIAL/ui" "$T/official/ui"
cp "$OFFICIAL/partition.sh" "$OFFICIAL/provision.sh" "$T/official/"
for f in Stage2.efi emmc_appsboot.mbn; do
    echo "$(sha "$OFFICIAL/DATA/$f")  official-talkman/DATA/$f" >> "$REPO/checksums.sha256"
done
mkrom() {  # mkrom FILE SDK DEVICES [entry]
    python3 -I - "$@" <<'PY'
import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr('META-INF/com/android/metadata', 'post-sdk-level=%s\npre-device=%s\n' % tuple(sys.argv[2:4]))
    z.writestr('META-INF/com/google/android/update-binary', 'fake')
    z.writestr('boot.img', b'ANDROID!' + os.urandom(3 * 4096 - 8))
    for name in sys.argv[4:]:
        z.writestr(name, 'fake')
PY
}
ROM="$T/rom/lineage-24.0-20261230-UNOFFICIAL-talkman.zip"; mkrom "$ROM" 37 talkman,bullhead
XL="$T/rom/lineage-24.0-20261221-UNOFFICIAL-cityman.zip"; mkrom "$XL" 37 cityman
# The build with the 7.3 kernel, and a package of Google apps
K7="$T/rom/lineage-24.0-20261231-UNOFFICIAL-talkman_mainline.zip"; mkrom "$K7" 37 talkman,talkman_mainline backuptool.sh super.00.gz
python3 -I -c "import sys,zipfile; zipfile.ZipFile(sys.argv[1],'w').writestr('META-INF/com/google/android/update-binary','gapps')" "$T/gapps.zip"
(cd "$T/rom" && sha256sum *.zip > SHA256SUMS)
LK_SHA=$(sha "$REPO/lk/talkman/emmc_appsboot.mbn"); OFF_LK_SHA=$(sha "$OFFICIAL/DATA/emmc_appsboot.mbn")
TWRP_SHA=$(sha "$TWRP"); OFF_TWRP_SHA=$(sha "$OFF_TWRP"); MODEM_SHA=$(sha "$OFFICIAL/DATA/modem.img"); ROM_SHA=$(sha "$ROM"); K7_SHA=$(sha "$K7"); GAPPS_SHA=$(sha "$T/gapps.zip")

# run NAME SOC STATE STDIN [installer args...]; each run has its own copy and EFIESP,
# so the runs go on at the same time.
run() {
    local name=$1 soc=$2 state=$3 input=$4; shift 4
    local d="$T/$name"; mkdir -p "$d/efiesp/EFI/Microsoft/BOOT" "$d/efiesp/Windows/System32/BOOT"
    cp -r "$REPO" "$d/inst"; echo original-bcd > "$d/efiesp/EFI/Microsoft/BOOT/BCD"; echo "$state" > "$d/state"
    local dev=(-Device talkman); [ -z "${MENU:-}" ] || dev=()
    # LIMIT: seconds, for the runs that would wait for a phone that is not there.
    # IN_FOLDER: this ROM goes in the rom folder, for the installer to find it.
    [ -z "${IN_FOLDER:-}" ] || { mkdir -p "$d/inst/rom"; cp "$IN_FOLDER" "$T/rom/SHA256SUMS" "$d/inst/rom/"; }
    printf '%b' "$input" | FAKE_STATE="$d" FAKE_ROM="${USED_ROM:-$ROM}" FAKE_SOC="$soc" timeout "${LIMIT:-0}" pwsh -NoProfile -File "$d/inst/installer.ps1" \
        -NoElevate -AdbPath "$HERE/fake/adb" -FastbootPath "$HERE/fake/fastboot" "${dev[@]}" "$@" > "$d/out.txt" 2>&1
    echo $? > "$d/rc"
}
check() {  # check NAME DESCRIPTION COMMAND
    if ( cd "$T/$1" && eval "$3" ) >/dev/null 2>&1; then PASS=$((PASS + 1)); echo "  ok   $1: $2"
    else FAIL=$((FAIL + 1)); echo "  FAIL $1: $2"; fi
}
full() { local n=$1 soc=$2 in=$3; shift 3; run "$n" "$soc" msd "$in" -Mode Full -EfiEsp "$T/$n/efiesp" -OfficialDir "$T/official" "$@"; }
echo "work dir: $T"
full prepare 251 '\nYES\nERASE\n' -PrepareOnly -Twrp "$TWRP" &
full prepare-offlk 251 '\nYES\nERASE\n' -PrepareOnly -OfficialLk -Twrp "$TWRP" &
full prepare-offtwrp 251 '\nYES\nERASE\n' -PrepareOnly -Twrp "$OFF_TWRP" &
full wrong-phone 207 '\nYES\nERASE\n' -PrepareOnly -Twrp "$TWRP" &
full wrong-phone-offlk 207 '\nYES\nERASE\n' -PrepareOnly -OfficialLk -Twrp "$TWRP" &
full no-erase 251 '\nYES\nno\n' -PrepareOnly -Twrp "$TWRP" &
full soc-unknown '' '\nYES\nERASE\n' -PrepareOnly -Twrp "$TWRP" &
full with-rom 251 '\nYES\nERASE\n' -Twrp "$TWRP" -Rom "$ROM" &
run resume-part 251 fastboot 'ERASE\n' -Mode Full -Resume Partition -PrepareOnly -Twrp "$TWRP" -OfficialDir "$T/official" &
# A Lumia 950 XL connected next to the 950.
FAKE_OTHERS='7c6d5e4f=device=207' full others-full 251 '\nYES\nERASE\n' -PrepareOnly -OfficialLk -Twrp "$TWRP" &
FAKE_OTHERS='7c6d5e4f=device=207' run others-resume 251 fastboot 'ERASE\n' -Mode Full -Resume Partition -PrepareOnly -Twrp "$TWRP" -OfficialDir "$T/official" &
FAKE_OTHERS='7c6d5e4f=fastboot=207' run others-update 251 fastboot '' -Mode Update -PrepareOnly -Twrp "$TWRP" &
FAKE_OTHERS='7c6d5e4f=device=207' run others-serial 251 fastboot '' -Mode Update -PrepareOnly -Twrp "$TWRP" -Serial 7c6d5e4f &
FAKE_LK=cityman LIMIT=20 run lk-xl 207 fastboot '' -Mode Full -Resume Modem -PrepareOnly -Twrp "$TWRP" -OfficialDir "$T/official" &
# Started without options: phone 2, mode 1, no ROM in the rom folder.
MENU=1 run menu 251 msd '2\n1\ny\n\nYES\nERASE\n' -EfiEsp "$T/menu/efiesp" -OfficialDir "$T/official" -Twrp "$TWRP" &
LIMIT=20 run resume-xl 207 recovery '' -Mode Full -Resume Modem -PrepareOnly -Twrp "$TWRP" -OfficialDir "$T/official" &
run lk-only 251 fastboot '' -Mode Update -PrepareOnly -Twrp "$TWRP" &
run lk-only-xl 207 fastboot '' -Mode Update -PrepareOnly -Twrp "$TWRP" &
run clean 251 fastboot 'ERASE\n' -Mode Clean -Twrp "$TWRP" -Rom "$ROM" &
run clean-xlrom 251 fastboot 'ERASE\n' -Mode Clean -Twrp "$TWRP" -Rom "$XL" &
run clean-offtwrp 251 fastboot 'ERASE\n' -Mode Clean -Twrp "$OFF_TWRP" -Rom "$ROM" &
# With the 7.3 kernel: from the rom folder, with Google apps, over both builds, and back.
IN_FOLDER="$K7" USED_ROM="$K7" run k7-clean 251 fastboot 'ERASE\n' -Mode Clean -Twrp "$TWRP" &
USED_ROM="$K7" run k7-gapps 251 fastboot 'ERASE\n' -Mode Clean -Twrp "$TWRP" -Rom "$K7" -Gapps "$T/gapps.zip" &
FAKE_INSTALLED='sdk=37 lineage=24.0 device=talkman gapps=yes' USED_ROM="$K7" run k7-update 251 fastboot '' -Mode Update -Twrp "$TWRP" -Rom "$K7" &
FAKE_INSTALLED='layout=super' USED_ROM="$K7" run k7-again 251 fastboot '' -Mode Update -Twrp "$TWRP" -Rom "$K7" &
FAKE_INSTALLED='layout=super' run k7-back 251 fastboot '' -Mode Update -Twrp "$TWRP" -Rom "$ROM" &
FAKE_INSTALLED='sdk=37 lineage=24.0 device=talkman gapps=yes' run update-gapps 251 fastboot '' -Mode Update -Twrp "$TWRP" -Rom "$ROM" &
run clean-prepare 251 fastboot '' -Mode Clean -PrepareOnly -Twrp "$TWRP" &
wait

check prepare 'exit code 0' '[ "$(cat rc)" = 0 ]'
check prepare 'Lumia 950 LK on EFIESP, original BCD saved' 'cmp efiesp/emmc_appsboot.mbn "$REPO/lk/talkman/emmc_appsboot.mbn" && grep -q original-bcd inst/backups/talkman-*/EFIESP/EFI/Microsoft/BOOT/BCD'
check prepare 'official Lumia 950 TWRP first, SoC checked before the backup and partition.sh' 'grep -m1 "fastboot boot" calls.log | grep -q official/DATA/twrp.img && awk "/check-soc 251/{c=1} /helper.sh backup|partition.sh/{exit !c}" calls.log'
check prepare '15 provisioning partitions saved' '[ "$(ls inst/backups/talkman-*/provisioned/*.bin | wc -l)" = 15 ]'
check prepare 'A17 TWRP in recovery, official modem' 'grep -qx "recovery $TWRP_SHA" flashed && grep -qx "modem $MODEM_SHA" flashed && [ "$(wc -l < flashed)" = 2 ]'
check prepare 'provisioned, LK checked in aboot' '[ -f provisioned ] && grep -q "check-android $LK_SHA" calls.log'
check prepare 'no ROM asked or installed, no wipe, phone left in TWRP' '[ ! -f installed ] && [ ! -f wiped ] && [ "$(cat state)" = recovery ] && ! grep -q "Checking the ROM" out.txt && grep -q "no ROM installed" out.txt'
check prepare-offlk 'official LK on EFIESP and checked in aboot' '[ "$(cat rc)" = 0 ] && cmp efiesp/emmc_appsboot.mbn "$OFFICIAL/DATA/emmc_appsboot.mbn" && grep -q "check-android $OFF_LK_SHA" calls.log'
check prepare-offtwrp 'official TWRP accepted without a ROM, with a warning' '[ "$(cat rc)" = 0 ] && grep -qx "recovery $OFF_TWRP_SHA" flashed && grep -q "is the official TWRP" out.txt'
check wrong-phone 'a 950 XL stops before backup, partitions and flash' '[ "$(cat rc)" = 1 ] && [ ! -f partitioned ] && [ ! -f flashed ] && grep -q "not a Lumia 950 (talkman)" out.txt'
check wrong-phone 'the resume command keeps -Device and -PrepareOnly' 'grep -q "installer.bat -Device talkman -Mode Full -Resume Partition -PrepareOnly\$" out.txt'
check wrong-phone-offlk 'and -OfficialLk' 'grep -q "installer.bat -Device talkman -Mode Full -Resume Partition -PrepareOnly -OfficialLk\$" out.txt'
check resume-xl 'resume with a 950 XL in TWRP: left alone' '[ "$(cat rc)" = 124 ] && [ ! -f flashed ] && [ ! -f lk-fixed ] && ! grep -q "reboot" calls.log && grep -q "not a Lumia 950 (Lumia 950 XL): it is not touched" out.txt'
check lk-xl 'a 950 XL that says its model in fastboot is left alone' '[ "$(cat rc)" = 124 ] && [ ! -f flashed ] && ! grep -q "fastboot boot" calls.log && grep -q "it is not touched" out.txt'
check others-full 'full install next to a 950 XL: no question, the 950 XL is not touched' '[ "$(cat rc)" = 0 ] && [ -f partitioned ] && [ -f provisioned ] && [ ! -e others-touched ] && [ ! -e serials.log ] && ! grep -q "More than one phone" out.txt'
check others-resume 'resume next to a 950 XL' '[ "$(cat rc)" = 0 ] && [ -f partitioned ] && [ ! -e others-touched ] && [ ! -e serials.log ] && ! grep -q "More than one phone" out.txt'
check others-update 'LK update next to a 950 XL in fastboot' '[ "$(cat rc)" = 0 ] && [ "$(cat lk-written)" = "$LK_SHA" ] && [ ! -e others-touched ] && [ ! -e serials.log ]'
check others-serial '-Serial of the 950 XL refused' '[ "$(cat rc)" = 1 ] && [ ! -e others-touched ] && [ ! -f lk-written ] && grep -q "7c6d5e4f is not a Lumia 950 (talkman)" out.txt'
check menu 'phone and mode from the menu, no ROM: prepares the 950' '[ "$(cat rc)" = 0 ] && [ -f partitioned ] && [ -f provisioned ] && [ ! -f installed ] && cmp efiesp/emmc_appsboot.mbn "$REPO/lk/talkman/emmc_appsboot.mbn"'
check no-erase 'ERASE not typed: nothing erased' '[ "$(cat rc)" = 1 ] && [ ! -f partitioned ] && [ ! -f flashed ]'
check soc-unknown 'SoC not readable: warning, goes on' '[ "$(cat rc)" = 0 ] && grep -q "could not be read" out.txt'
check with-rom 'full install with the ROM' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ] && [ -f wiped ] && [ "$(cat state)" = off ]'
check resume-part 'resumes from LK without touching EFIESP' '[ "$(cat rc)" = 0 ] && [ -f partitioned ] && [ -f provisioned ] && grep -q original-bcd efiesp/EFI/Microsoft/BOOT/BCD'
check lk-only 'only the LK replaced' '[ "$(cat rc)" = 0 ] && [ "$(cat lk-written)" = "$LK_SHA" ] && [ ! -f flashed ] && [ ! -f wiped ] && [ ! -f installed ]'
check lk-only-xl 'a 950 XL keeps its LK' '[ "$(cat rc)" = 1 ] && [ ! -f lk-written ]'
check clean 'clean install' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $ROM_SHA" ] && [ "$(cat lk-written)" = "$LK_SHA" ]'
check clean-xlrom 'ROM of the 950 XL refused, phone untouched' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log && grep -q "not for the Lumia 950 (talkman)" out.txt'
check clean-offtwrp 'official TWRP refused with a ROM' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log && grep -q "not the expected file" out.txt'
check k7-clean 'ROM with the 7.3 kernel found in the rom folder and installed' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $K7_SHA" ] && [ -f wiped ] && grep -q "with the 7.3 kernel" out.txt'
check k7-gapps 'the new TWRP is started before the Google apps' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "$(printf "sideload %s\nreboot recovery\nsideload %s" $K7_SHA $GAPPS_SHA)" ]'
check k7-update 'over the 3.10 build with Google apps: no package asked, no wipe' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $K7_SHA" ] && [ ! -f wiped ] && grep -q "keeps the Google apps" out.txt'
check k7-again 'over the same build: no question, no wipe' '[ "$(cat rc)" = 0 ] && [ "$(cat installed)" = "sideload $K7_SHA" ] && [ ! -f wiped ]'
check k7-back 'back to the 3.10 build without formatting: refused' '[ "$(cat rc)" = 1 ] && [ ! -f installed ] && [ ! -f lk-written ] && grep -q "use the Clean mode" out.txt'
check update-gapps 'a 3.10 build over Google apps still asks for the package' '[ "$(cat rc)" = 1 ] && [ ! -f installed ] && grep -q "has Google apps" out.txt'
check clean-prepare '-PrepareOnly refused in Clean' '[ "$(cat rc)" = 1 ] && ! grep -qE "fastboot boot|reboot" calls.log'
echo "passed: $PASS, failed: $FAIL (outputs in $T)"
[ $FAIL -eq 0 ]
