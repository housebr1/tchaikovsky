#!/bin/sh
# Restarts librespot when it has lost Spotify and is not coming back.
#
# After a Wi-Fi drop librespot normally logs a failure and then, within seconds,
# either another failure (it retries every 10s) or a recovery. Twice it logged
# "Websocket peer does not respond" and then nothing for hours (2026-12-19
# 23:09, 2026-12-20 16:48): process up, device dead in the Spotify app. So the
# sign is a failure that is still the last connection line minutes later.
#
# Installed as /usr/local/sbin/librespot-watchdog.sh, run by
# librespot-watchdog.service.

UNIT=${UNIT:-raspotify}
INTERVAL=${INTERVAL:-30}         # seconds between checks
STUCK_AFTER=${STUCK_AFTER:-120}  # age of the failure before it counts as stuck
PLAYING_BYTES=100000             # written in 3s; a song writes about 530000

# Any of these lines says something about the connection to Spotify...
LINES='dealer\]|spirc\]|core::session\]|Spirc shut down'
# ...and these say it was lost.
LOST='does not respond|Error while connecting|Websocket connection failed|unexpected shutdown|Spirc shut down'

written() {
    awk '/^wchar/ {print $2}' "/proc/$1/io" 2>/dev/null
}

held=
while :; do
    sleep "$INTERVAL"
    pid=$(systemctl show -p MainPID --value "$UNIT")
    # Lines from before the last restart must not trigger another one.
    run=$(systemctl show -p InvocationID --value "$UNIT")
    if [ "${pid:-0}" -eq 0 ] || [ -z "$run" ]; then
        continue
    fi
    last=$(journalctl -q "_SYSTEMD_INVOCATION_ID=$run" -g "$LINES" -n 1 -o short-unix --no-pager)
    if ! printf '%s\n' "$last" | grep -qE "$LOST"; then
        held=
        continue
    fi
    at=${last%%.*}
    age=$(( $(date +%s) - at ))
    if [ "$age" -lt "$STUCK_AFTER" ]; then
        continue
    fi
    # It can play on through its queue without Spotify. Let the music finish.
    before=$(written "$pid")
    sleep 3
    after=$(written "$pid")
    if [ -z "$before" ] || [ -z "$after" ]; then
        continue
    fi
    if [ $((after - before)) -ge "$PLAYING_BYTES" ]; then
        if [ -z "$held" ]; then
            echo "$UNIT lost Spotify ${age}s ago but is still playing, waiting"
        fi
        held=1
        continue
    fi
    held=
    echo "$UNIT lost Spotify ${age}s ago and has not recovered, restarting it"
    systemctl restart "$UNIT"
done
