#!/system/bin/sh
LOG=/tmp/songyuan-touch-init.log
FW=/odm/firmware/focaltech_ts_fw_songyuan.bin
MOD1_PREBUILT=/vendor/lib/modules/1.1/xiaomi_touch.ko
MOD2_PREBUILT=/vendor/lib/modules/1.1/focaltech_touch_3685g_1.ko
MOD1_DLKM=/vendor_dlkm/lib/modules/xiaomi_touch.ko
MOD2_DLKM=/vendor_dlkm/lib/modules/focaltech_touch_3685g_1.ko
SEARCH=/sys/module/firmware_class/parameters/path
VERSION=/sys/bus/spi/devices/spi19.0/fts_fw_version
RAW=/sys/class/touch/touch_dev/enable_touch_raw
SHA=7a5e927deeda12ac9fe8ea0dbdd673702222ddccbc37088ffc84d7c328b85fcc
log(){ echo "$*" >>"$LOG"; }
loaded(){ [ -d "/sys/module/$1" ] || grep -q "^$1 " /proc/modules 2>/dev/null; }
load_mod(){
    mod_name="$1"
    first="$2"
    second="$3"
    if loaded "$mod_name"; then
        return 0
    fi
    if [ -r "$first" ] && /system/bin/insmod "$first" >>"$LOG" 2>&1; then
        loaded "$mod_name" && return 0
    fi
    if [ -r "$second" ] && /system/bin/insmod "$second" >>"$LOG" 2>&1; then
        loaded "$mod_name" && return 0
    fi
    return 1
}
log 'start native Songyuan touch init'
i=0
while [ "$i" -lt 45 ]; do
    [ -r "$FW" ] && { [ -r "$MOD1_PREBUILT" ] || [ -r "$MOD1_DLKM" ]; } &&
        { [ -r "$MOD2_PREBUILT" ] || [ -r "$MOD2_DLKM" ]; } &&
        loaded panel_event_notifier && break
    i=$((i+1));sleep 1
done
[ -r "$FW" ] && { [ -r "$MOD1_PREBUILT" ] || [ -r "$MOD1_DLKM" ]; } &&
    { [ -r "$MOD2_PREBUILT" ] || [ -r "$MOD2_DLKM" ]; } &&
    loaded panel_event_notifier || { log 'FAIL prereq: FocalTech dependency/firmware';exit 1; }
ok=0;i=0
while [ "$i" -lt 20 ]; do
    output=$(wc -c <"$FW" 2>/dev/null);rc=$?
    set -- $output;n=${1:-}
    if [ "$rc" -eq 0 ]; then
        case "$n" in
            148352) ok=1;break ;;
            ''|*[!0-9]*) : ;;
            *) log 'FAIL firmware length';exit 1 ;;
        esac
    fi
    i=$((i+1));sleep 1
done
[ "$ok" -eq 1 ] || exit 1
ok=0;i=0
while [ "$i" -lt 20 ]; do
    h=$(/system/bin/sha256sum "$FW" 2>/dev/null);rc=$?
    digest=${h%% *}
    if [ "$rc" -eq 0 ] && [ "$digest" = "$SHA" ]; then ok=1;break;fi
    [ "$rc" -eq 0 ] && [ -n "$digest" ] && { log 'FAIL wrong hash';exit 1; }
    i=$((i+1));sleep 1
done
[ "$ok" -eq 1 ] || { log 'FAIL hash unavailable';exit 1; }
if [ -w "$SEARCH" ]; then printf '/odm/firmware\n' >"$SEARCH";fi
load_mod xiaomi_touch "$MOD1_PREBUILT" "$MOD1_DLKM" || exit 1
load_mod focaltech_touch_3685g_1 "$MOD2_PREBUILT" "$MOD2_DLKM" || exit 1
i=0;ver=
while [ "$i" -lt 30 ]; do
    if [ -r "$VERSION" ] && [ -w "$RAW" ]; then
        read -r ver <"$VERSION"
        case "$ver" in
            ''|0|0x0|0x00) : ;;
            *) break ;;
        esac
    fi
    i=$((i+1));sleep 1
done
case "$ver" in
    ''|0|0x0|0x00) log 'FAIL no FocalTech fw version';exit 1 ;;
esac
[ -w "$RAW" ] || { log 'FAIL enable_touch_raw not writable';exit 1; }
printf '0\n' >"$RAW" || exit 1
read -r value <"$RAW"
[ "$value" = 0 ] || exit 1
log "SUCCESS FocalTech fw=$ver raw=0"
