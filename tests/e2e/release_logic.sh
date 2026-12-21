#!/usr/bin/env bash
# ops/release.sh with stand-ins for helm and kubectl: whichever step fails, it must roll back and exit 1.
set -euo pipefail
cd "$(dirname "$0")/../.."; W=$(mktemp -d); export LOG=$W/log PATH="$W:$PATH"
printf '#!/usr/bin/env bash\necho "helm $*" >> "$LOG"\ncase "$*" in *status*) echo "{\\"version\\": 7}";; esac\nN=$(grep -c "^helm.* upgrade" "$LOG")\n[[ "$*" == *upgrade* && "$N" == "${FAIL_UPGRADE:-0}" ]] && exit 1 || exit 0\n' > "$W/helm"
printf '#!/usr/bin/env bash\necho "kubectl $*" >> "$LOG"\nN=$(grep -c "^kubectl.* exec" "$LOG")\n[[ "$*" == *exec* && "$N" == "${FAIL_EXEC:-0}" ]] && exit 1 || exit 0\n' > "$W/kubectl"
printf '#!/bin/sh\n' > "$W/sleep"; chmod +x "$W"/*
check() {   # what, expected exit, expected rollbacks
  : > "$LOG"; code=0; ops/release.sh v2 >/dev/null 2>&1 || code=$?
  n=$(grep -c 'rollback flotilla 7' "$LOG" || true)
  [ "$code" = "$2" ] && [ "$n" = "$3" ] && echo "ok: $1" || { echo "BAD: $1 (exit $code, rollbacks $n)"; exit 1; }
}
check "a good release" 0 0
FAIL_EXEC=1 check "the canary answers wrongly" 1 1
FAIL_EXEC=2 check "the canary fails with users" 1 1
for i in 1 2 3; do FAIL_UPGRADE=$i check "upgrade $i fails" 1 1; done
