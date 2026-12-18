#!/bin/sh
# Wi-Fi watchdog. The Pi has dropped off the network after about a day while
# everything else kept running (no SSH, gone from the Spotify app, Icecast
# still encoding). Ping the gateway; reconnect wlan0 if it stops answering,
# and reboot if reconnecting does not bring it back.
#
# Installed as /usr/local/sbin/wifi-watchdog.sh, run by wifi-watchdog.service.

IFACE=wlan0
INTERVAL=30          # seconds between checks
RECONNECT_AT=4       # failed checks before reconnecting (~2 min); again 8 later
REBOOT_AT=20         # failed checks before rebooting (~10 min)
MIN_UPTIME=900       # never reboot within 15 min of boot, so no reboot loop

# The speakers are only reachable on one connection, named by WIFI_CONNECTION
# in /etc/default/wifi-watchdog. When its access point drops (a router reboot
# did it nightly at 03:00), NetworkManager falls back to another saved network
# and stays there once the speakers' network is back: priority only decides
# which network to join, not whether to leave one. The fallback shares the
# subnet, so the gateway answers and nothing else here notices, yet every
# JoinSession to a speaker fails. Move back whenever it is in range. Unset
# leaves this check off.
WANT=${WIFI_CONNECTION:-}
RETURN_EVERY=10      # checks between attempts to return to $WANT (~5 min)
want_ssid=
if [ -n "$WANT" ]; then
    want_ssid=$(nmcli -g 802-11-wireless.ssid connection show "$WANT")
    if [ -z "$want_ssid" ]; then
        echo "no saved Wi-Fi connection named $WANT; not checking which network is up"
        WANT=
    fi
fi

fails=0
away=0
while :; do
    gw=$(ip -4 route show default dev "$IFACE" | awk '{print $3; exit}')
    if [ -n "$gw" ] && ping -c 3 -W 2 -I "$IFACE" "$gw" >/dev/null 2>&1; then
        if [ "$fails" -gt 0 ]; then
            echo "gateway $gw answering again after $fails failed check(s)"
        fi
        fails=0
        current=$(nmcli -g GENERAL.CONNECTION device show "$IFACE")
        if [ -z "$WANT" ]; then
            :
        elif [ "$current" = "$WANT" ]; then
            if [ "$away" -gt 0 ]; then
                echo "back on $WANT"
            fi
            away=0
        else
            if [ "$away" -eq 0 ]; then
                echo "on ${current:-nothing}, not $WANT; speakers are unreachable from here"
            fi
            if [ $((away % RETURN_EVERY)) -eq 0 ] &&
               nmcli -t -f SSID device wifi list ifname "$IFACE" --rescan yes |
                   grep -qxF "$want_ssid"; then
                echo "$want_ssid is in range, switching back to $WANT"
                nmcli connection up "$WANT" ifname "$IFACE"
            fi
            away=$((away + 1))
        fi
    else
        fails=$((fails + 1))
        echo "gateway ${gw:-<no default route>} not answering ($fails)"
        if [ "$fails" -eq 1 ]; then
            # The state at the moment it fails is what explains it later.
            /usr/sbin/iw dev "$IFACE" link
            nmcli -t -f DEVICE,STATE,CONNECTION device status
        fi
        if [ "$fails" -ge "$REBOOT_AT" ]; then
            if [ "$(cut -d. -f1 /proc/uptime)" -ge "$MIN_UPTIME" ]; then
                echo "reconnecting did not help, rebooting"
                systemctl reboot
            fi
        elif [ $((fails % 8)) -eq "$RECONNECT_AT" ]; then
            echo "reconnecting $IFACE"
            nmcli device disconnect "$IFACE"
            sleep 2
            nmcli device connect "$IFACE"
        fi
    fi
    sleep "$INTERVAL"
done
