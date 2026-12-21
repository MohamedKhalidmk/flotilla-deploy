#!/usr/bin/env bash
# Load every Caddy config with the real image, as the pods run it: not root, no capability but one, read-only.
set -euo pipefail
cd "$(dirname "$0")/../.."; W=$(mktemp -d); chmod 755 "$W"
ops/certs.sh "$W/certs" >/dev/null; mkdir "$W/c"; cp "$W/certs/ca.crt" "$W/c/"; cp "$W/certs/hub.crt" "$W/c/tls.crt"; cp "$W/certs/hub.key" "$W/c/tls.key"; chmod -R a+rX "$W/c"
part() { python3 -c 'import sys,re; t=sys.stdin.read(); d=[x for x in t.split("\n---") if "kind: ConfigMap" in x and re.search(r"name: "+sys.argv[1]+"\n",x)][0]; b=d.split("Caddyfile: |\n")[1]; print("\n".join(l[4:] for l in b.splitlines()))' "$1"; }
ON=policy.enabled=true,gateway.tls=true,edge.enabled=true,edge.serviceType=ClusterIP
helm template x helm/flotilla --set "$ON" | part gateway > "$W/gateway"
helm template x helm/flotilla --set "$ON" | part edge > "$W/edge"
helm template x helm/flotilla --set "$ON,canary.enabled=true,canary.tag=x" | part edge > "$W/edge-canary"
helm template x helm/hub | part hub > "$W/hub"
cp aws/serve/Caddyfile "$W/aws"
bad=0
for f in gateway edge edge-canary hub aws; do
  chmod a+r "$W/$f"
  if out=$(docker run --rm --user 10002 --read-only --tmpfs /tmp --cap-drop ALL --cap-add NET_BIND_SERVICE --security-opt no-new-privileges \
      -e XDG_DATA_HOME=/tmp -e XDG_CONFIG_HOME=/tmp -v "$W/$f:/etc/caddy/Caddyfile:ro" -v "$W/c:/certs:ro" caddy:2.10.2-alpine \
      caddy validate --config /etc/caddy/Caddyfile 2>&1); then echo "$f ok"; else echo "$f BAD"; echo "$out" | tail -3; bad=1; fi
done
exit $bad
