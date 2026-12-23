# Shared by the fake adb and fastboot: -s, and the other connected phones.
S=${FAKE_STATE:?}
SERIAL=0a1b2c3d

# fake_start TOOL ARGS...: handles -s SERIAL like the real tools and logs the command.
#   calls.log    the commands, without -s
#   serials.log  commands sent to a phone without naming it
fake_start() {
    local tool=$1 want= o; shift
    if [ "${1:-}" = -s ]; then want=$2; shift 2; fi
    FAKE_ARGS=("$@")
    for o in ${FAKE_OTHERS:-}; do
        [ "${o%%=*}" = "$want" ] || continue
        case "$tool $*" in
            'adb shell cat /sys/devices/soc0/soc_id') echo "${o##*=}"; exit 0 ;;
            'fastboot getvar lk2nd:compatible')
                case "${o##*=}" in 207) o=microsoft,cityman ;; 251) o=microsoft,talkman ;; *) o= ;; esac
                echo "lk2nd:compatible: $o" >&2; exit 0 ;;
        esac
        echo "$want: $tool $*" >> "$S/others-touched"; exit 1
    done
    echo "$tool $*" >> "$S/calls.log"
    case "$1" in devices|version|start-server) return ;; esac
    if [ -z "$want" ]; then
        echo "$tool $*" >> "$S/serials.log"
        if [ -n "${FAKE_OTHERS:-}" ]; then echo "error: more than one device/emulator" >&2; exit 1; fi
    elif [ "$want" != $SERIAL ]; then echo "error: device '$want' not found" >&2; exit 1; fi
}

# others adb|fastboot: their lines of 'devices'
others() {
    local o st
    for o in ${FAKE_OTHERS:-}; do
        st=${o#*=}; st=${st%%=*}
        if [ "$1" = fastboot ]; then [ "$st" = fastboot ] || continue; else [ "$st" != fastboot ] || continue; fi
        printf '%s\t%s\n' "${o%%=*}" "$st"
    done
}
