#!/system/bin/sh

TAG="LapisDisplayWakeup"
HAL="vendor.displayfeatureaidl-hal"
NODE="/dev/mi_display/disp_feature"
NODE_SYSFS="/sys/class/mi_display/disp_feature/dev"
CONTEXT="u:object_r:vendor_displayfeature_device:s0"

log_msg() {
    /system/bin/log -t "$TAG" "$1"
}

get_wakefulness() {
    /system/bin/dumpsys power 2>/dev/null |
        /system/bin/sed -n 's/^ *mWakefulness=//p' |
        /system/bin/head -n 1
}

ensure_display_node() {
    if [ ! -e "$NODE" ] && [ -r "$NODE_SYSFS" ]; then
        dev="$(/system/bin/cat "$NODE_SYSFS" 2>/dev/null)"
        case "$dev" in
            *:*)
                major="${dev%%:*}"
                minor="${dev##*:}"
                case "$major:$minor" in
                    *[!0-9:]*|"")
                        log_msg "Invalid display device number: $dev"
                        return 1
                        ;;
                esac
                /system/bin/mkdir -p /dev/mi_display
                if ! /system/bin/mknod "$NODE" c "$major" "$minor"; then
                    log_msg "Failed to create $NODE ($dev)"
                    return 1
                fi
                /system/bin/chown 1000:1000 "$NODE"
                /system/bin/chmod 0660 "$NODE"
                ;;
            *)
                log_msg "Invalid display device number: $dev"
                return 1
                ;;
        esac
    fi

    if [ ! -e "$NODE" ]; then
        log_msg "Display feature node is unavailable"
        return 1
    fi

    /system/bin/restorecon "$NODE" 2>/dev/null
    if ! /system/bin/ls -Z "$NODE" 2>/dev/null |
        /system/bin/grep -q "$CONTEXT"; then
        /system/bin/chcon "$CONTEXT" "$NODE" 2>/dev/null || {
            log_msg "Failed to label $NODE"
            return 1
        }
    fi

    if ! /system/bin/ls -Z "$NODE" 2>/dev/null |
        /system/bin/grep -q "$CONTEXT"; then
        log_msg "Unexpected SELinux label on $NODE"
        return 1
    fi

    return 0
}

restart_display_hal() {
    if [ "$(/system/bin/getprop "init.svc.$HAL")" != "running" ]; then
        log_msg "Display feature HAL is not running"
        return 1
    fi

    if ! ensure_display_node; then
        log_msg "Skip HAL restart because display node setup failed"
        return 1
    fi

    old_pid="$(/system/bin/getprop "init.svc_debug_pid.$HAL")"
    /system/bin/setprop ctl.restart "$HAL"

    attempt=0
    while [ "$attempt" -lt 10 ]; do
        state="$(/system/bin/getprop "init.svc.$HAL")"
        pid="$(/system/bin/getprop "init.svc_debug_pid.$HAL")"
        if [ "$state" = "running" ] &&
            { [ -z "$old_pid" ] || [ "$pid" != "$old_pid" ]; }; then
            log_msg "Restarted $HAL after screen wake"
            return 0
        fi
        attempt=$((attempt + 1))
        /system/bin/sleep 1
    done

    log_msg "$HAL did not return to running after restart"
    return 1
}

log_msg "Service started"
while [ "$(/system/bin/getprop sys.boot_completed)" != "1" ]; do
    /system/bin/sleep 2
done

/system/bin/sleep 15
ensure_display_node
last_wakefulness="$(get_wakefulness)"
log_msg "Monitoring wakefulness from $last_wakefulness"

while true; do
    wakefulness="$(get_wakefulness)"
    if [ "$wakefulness" = "Awake" ] && [ "$last_wakefulness" != "Awake" ]; then
        /system/bin/sleep 2
        if [ "$(get_wakefulness)" = "Awake" ]; then
            restart_display_hal
        fi
    fi

    last_wakefulness="$wakefulness"
    /system/bin/sleep 2
done
