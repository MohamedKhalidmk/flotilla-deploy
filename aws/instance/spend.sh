#!/bin/bash
# The shared spend ledger (Flotilla flotilla/rl/spend.py, standard library only) with this instance's rate and disk:
#     spend.sh tick | show | check --limit <usd>
# The learner reads and ticks the same file (--spend-ledger /data/rl/spend.json) as uid 1000, so this runs as uid 1000
# too: the ledger and its temporary file always belong to the user who rewrites them.
# FLOTILLA_ENV and FLOTILLA_DIR override the settings file and the checkout (tests).
set -eu
. "${FLOTILLA_ENV:-/etc/flotilla-live.env}"
cmd=$1
shift
cd "${FLOTILLA_DIR:-/opt/flotilla}"
AS=()
if [ "$(id -u)" = 0 ]; then AS=(setpriv --reuid=1000 --regid=1000 --clear-groups); fi
exec ${AS[@]+"${AS[@]}"} python3 -m flotilla.rl.spend "$cmd" --ledger "${DATA:-/data}/rl/spend.json" \
  --usd-per-hour "$OD_USD_HOUR" --disk-gb "$ROOT_GB" "$@"
