#!/bin/bash
# traccar-report.sh — report this Mac's location to a Traccar server
# using the OsmAnd protocol.
#
# Configuration lives in traccar-client.conf next to this script
# (see traccar-client.conf.example). No server or device values are
# hardcoded here.
#
# The location fix comes from the traccar-loc helper (CoreLocation)
# located next to this script, or from $TRACCAR_HELPER if set.
# Every run appends one line to traccar-client.log next to this script.

set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="${TRACCAR_CONF:-$DIR/traccar-client.conf}"
LOG="$DIR/traccar-client.log"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S %z') $*" >> "$LOG"; }

if [ ! -f "$CONF" ]; then
    log "ERROR: config not found: $CONF"
    exit 1
fi

# Config is simple KEY=VALUE lines: TRACCAR_URL, TRACCAR_DEVICE_ID
# shellcheck disable=SC1090
. "$CONF"

if [ -z "${TRACCAR_URL:-}" ] || [ -z "${TRACCAR_DEVICE_ID:-}" ]; then
    log "ERROR: TRACCAR_URL / TRACCAR_DEVICE_ID not set in $CONF"
    exit 1
fi

HELPER="${TRACCAR_HELPER:-$DIR/traccar-loc}"
if [ ! -x "$HELPER" ]; then
    log "ERROR: location helper not executable: $HELPER"
    exit 1
fi

FIX="$("$HELPER" 2>>"$LOG")"
RC=$?
if [ $RC -ne 0 ] || [ -z "$FIX" ]; then
    log "ERROR: location helper failed (rc=$RC)"
    exit 1
fi

LAT="$(echo "$FIX" | cut -d, -f1)"
LON="$(echo "$FIX" | cut -d, -f2)"
ACC="$(echo "$FIX" | cut -d, -f3)"
# Traccar expects a whole-number accuracy; drop any fractional part.
ACC="${ACC%%.*}"
[ -z "$ACC" ] && ACC=0
TS="$(date +%s)"

HTTP="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 -A 'traccar-laptop-client/2.0' -X POST "$TRACCAR_URL/" \
    --data-urlencode "id=$TRACCAR_DEVICE_ID" \
    --data-urlencode "lat=$LAT" \
    --data-urlencode "lon=$LON" \
    --data-urlencode "timestamp=$TS" \
    --data-urlencode "accuracy=$ACC")"
CURL_RC=$?

if [ $CURL_RC -eq 0 ] && [ "$HTTP" = "200" ]; then
    log "OK lat=$LAT lon=$LON acc=$ACC ts=$TS http=$HTTP"
    exit 0
fi

log "ERROR: POST failed curl_rc=$CURL_RC http=$HTTP lat=$LAT lon=$LON"
exit 1
