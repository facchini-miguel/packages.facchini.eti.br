#!/bin/bash
# Creates or updates the packages Compose (deploy/compose.yml) in Dokploy, deploys it and checks
# it. Runs ON the VPS as facchini (sudo without a password): the VPS runs it by itself after a merge
# that changes deploy/ (README, "Changing the server side"), and deploy/apply.sh copies it there and
# runs it by hand. Safe to run again: it updates what exists.
#
#   setup.sh [--title <text>]   the title of Dokploy's deployment
#
# A line that starts with "   WARN: " is for the owner to read even when the run passes.
#
# The HTTPS certificate comes from Let's Encrypt (Dokploy's Traefik) once the DNS of
# packages.facchini.eti.br points to this server. Before that the repositories already answer
# here (checked through Traefik on this server); run this again after changing the DNS and it
# waits for the certificate.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
STATE=${PACKAGES_STATE:-$HOME/.packages}
HOST=packages.facchini.eti.br

title=setup.sh
while [ $# -gt 0 ]; do
  case $1 in
    --title) title=${2:?--title needs a text}; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# One deploy at a time on the VPS: its other deploy scripts take the same lock and say these words.
exec 9>"${DEPLOY_LOCK:-$HOME/.vps-deploy.lock}"
flock -n 9 || { echo "another deploy.sh is running" >&2; exit 1; }

KEY=$(tr -d '[:space:]' < ~/.dokploy-api-key)
api() {  # api <route> [json or @file]
  curl -fsS -m 60 -H "x-api-key: $KEY" -H "Content-Type: application/json" \
    ${2:+-X POST -d "$2"} "http://127.0.0.1:3000/api/$1"
}
json_file() {  # json_file <file> <python expression over env>: writes a JSON body to a file
  python3 -c "import json, os; json.dump($2, open('$1', 'w'))"
}
mkdir -p "$STATE"
chmod 700 "$STATE"

echo "== Dokploy: project Packages, Compose packages"
if [ -s "$STATE/compose-id" ]; then
  ID=$(cat "$STATE/compose-id")
  COMPOSE_FILE="$(cat "$HERE/compose.yml")" ID="$ID" \
    json_file /tmp/packages-body.json '{"composeId": os.environ["ID"], "composeFile": os.environ["COMPOSE_FILE"]}'
  api compose.update @/tmp/packages-body.json >/dev/null
  echo "   updated ($ID)"
else
  project=$(api project.all | python3 -c '
import json,sys
print(next((p["projectId"] for p in json.load(sys.stdin) if p["name"] == "Packages"), ""))')
  if [ -z "$project" ]; then
    api project.create '{"name": "Packages", "description": "packages.facchini.eti.br: apt and dnf/zypper repositories"}' >/dev/null
    project=$(api project.all | python3 -c '
import json,sys
print(next(p["projectId"] for p in json.load(sys.stdin) if p["name"] == "Packages"))')
  fi
  environment=$(api project.all | PROJECT="$project" python3 -c '
import json, os, sys
p = next(p for p in json.load(sys.stdin) if p["projectId"] == os.environ["PROJECT"])
print(p["environments"][0]["environmentId"])')
  COMPOSE_FILE="$(cat "$HERE/compose.yml")" ENVIRONMENT="$environment" \
    json_file /tmp/packages-body.json '{"name": "packages", "appName": "packages", "environmentId": os.environ["ENVIRONMENT"], "composeType": "docker-compose", "sourceType": "raw", "composeFile": os.environ["COMPOSE_FILE"]}'
  ID=$(api compose.create @/tmp/packages-body.json \
    | python3 -c 'import json,sys; print((json.load(sys.stdin) or {}).get("composeId", ""))' || true)
  if [ -z "$ID" ]; then  # the response may not carry it: look it up in the project
    ID=$(api project.all | PROJECT="$project" python3 -c '
import json, os, sys
p = next(p for p in json.load(sys.stdin) if p["projectId"] == os.environ["PROJECT"])
print(next(c["composeId"] for e in p["environments"] for c in e.get("compose", []) if c["name"] == "packages"))')
  fi
  echo "$ID" > "$STATE/compose-id"
  echo "   created ($ID)"
fi
rm -f /tmp/packages-body.json

# Compose does not recreate a container when only a "configs:" content changes: the fingerprint
# of compose.yml is a label of both services, so any change recreates them.
echo "== Settings (.env): the configuration fingerprint"
api "compose.one?composeId=$ID" | ID="$ID" HASH="$(sha256sum "$HERE/compose.yml" | cut -c1-12)" python3 -c '
import json, os, sys
env = (json.load(sys.stdin).get("env") or "").splitlines()
lines = [l for l in env if not l.startswith("CONFIG_HASH=")] + ["CONFIG_HASH=" + os.environ["HASH"]]
json.dump({"composeId": os.environ["ID"], "env": "\n".join(lines)}, open("/tmp/packages-env.json", "w"))'
api compose.update @/tmp/packages-env.json >/dev/null
rm -f /tmp/packages-env.json
echo "   saved in Dokploy"

echo "== Deploy"
newest_deployment() {  # "<id> <status>" of this Compose's newest deployment
  api "deployment.allByCompose?composeId=$ID" | python3 -c '
import json, sys
d = json.load(sys.stdin)  # newest first
print(d[0]["deploymentId"], d[0]["status"]) if d else print("- -")'
}
# Dokploy runs one deploy at a time: this one may wait behind another project's, so wait for a
# NEW deployment to show up and finish, not for the Compose's status (still the last one's). New is
# told by its id: Dokploy keeps only the last ones, so their number stops growing.
read -r before _ < <(newest_deployment)
ID="$ID" TITLE="$title" json_file /tmp/packages-deploy.json '{"composeId": os.environ["ID"], "title": os.environ["TITLE"]}'
api compose.deploy @/tmp/packages-deploy.json >/dev/null
rm -f /tmp/packages-deploy.json
for _ in $(seq 1 120); do
  read -r newest status < <(newest_deployment)
  [ "$newest" != "$before" ] && [ "$status" != running ] && [ "$status" != queued ] && break
  sleep 10
done
[ "$newest" != "$before" ] && [ "$status" = "done" ] \
  || { echo "Dokploy's deploy: $([ "$newest" = "$before" ] && echo "did not start" || echo "$status")" >&2; exit 1; }
APP=$(api "compose.one?composeId=$ID" | python3 -c 'import json,sys; print(json.load(sys.stdin)["appName"])')
container() {  # container <service>: the running container of that service
  sudo docker ps -q --filter "label=com.docker.compose.project=$APP" \
    --filter "label=com.docker.compose.service=$1" | head -1
}
echo "   done (Compose $APP)"

echo "== First copy (fetcher: clone the branch publicado)"
for _ in $(seq 1 60); do
  web=$(container web)
  [ -n "$web" ] && sudo docker exec "$web" test -f /srv/packages/current/facchini.asc && break
  sleep 5
done
sudo docker logs --tail 3 "$(container fetcher)" 2>&1 | sed 's/^/   /'
sudo docker exec "$(container web)" test -f /srv/packages/current/facchini.asc \
  || { echo "Nothing to serve: see the fetcher's log (docker logs $(container fetcher))" >&2; exit 1; }

echo "== Checks through Traefik, on this server (the certificate is not checked here)"
check() {  # check <expected code> <description> <path or URL>
  local expected=$1 what=$2 url=$3 code
  [[ "$url" == http* ]] || url="https://$HOST$url"
  code=$(curl -sk -m 20 -o /dev/null -w '%{http_code}' --resolve "$HOST:443:127.0.0.1" \
    --resolve "$HOST:80:127.0.0.1" "$url") || true  # no answer: 000, said below
  if [ "$code" = "$expected" ]; then
    printf '   %-46s %s ok\n' "$what" "$code"
  else
    echo "   WARN: $what: $code (expected $expected)"
  fi
}
check 200 "home page (listing)" /
check 200 "signing key" /facchini.asc
check 200 "apt: InRelease" /kaladrius/deb/dists/stable/InRelease
check 200 "apt: kaladrius.sources" /kaladrius/deb/kaladrius.sources
check 200 "dnf/zypper: repomd.xml" /kaladrius/rpm/repodata/repomd.xml
check 200 "dnf/zypper: kaladrius.repo" /kaladrius/rpm/kaladrius.repo
check 200 "versoes.txt" /versoes.txt
# Dokploy's Traefik redirects every http request itself (301) before the router.
check 301 "http goes to https" "http://$HOST/"

echo "== DNS and certificates"
here=" $(hostname -I) "
valid() {  # valid <host>: Traefik here serves a certificate curl trusts for it
  curl -sS -m 10 -o /dev/null --resolve "$1:443:127.0.0.1" "https://$1/" 2>/dev/null
}
pending=""
# Asked to the domain's own name servers, as Let's Encrypt does: this server's resolver may keep
# the old address for up to the records' TTL (an hour).
nameserver=$(dig +short NS "${HOST#*.}" | head -1) || true  # no answer: the default below
# shellcheck disable=SC2066  # one host today
for host in "$HOST"; do
  points=$(dig +short A "$host" @"${nameserver:-a.sec.dns.br}" | tail -1) || true
  if valid "$host"; then
    printf '   %-24s DNS %-16s certificate ok\n' "$host" "$points"
  elif [[ "$here" == *" $points "* ]]; then
    pending="$pending $host"
    printf '   %-24s DNS %-16s points here, certificate pending\n' "$host" "$points"
  else
    echo "   WARN: $host: the DNS says '$points', not this server: change it at Registro.br, then run this again"
  fi
done
if [ -n "$pending" ]; then
  # Traefik asks Let's Encrypt again when the routers come back.
  echo "   restarting nginx so Traefik asks Let's Encrypt for:$pending"
  sudo docker restart "$(container web)" >/dev/null
  for host in $pending; do
    for _ in $(seq 1 36); do valid "$host" && break; sleep 5; done
    if valid "$host"; then
      printf '   %-24s certificate ok\n' "$host"
    else
      echo "   WARN: $host: the certificate is still missing: see docker logs dokploy-traefik"
    fi
  done
fi
echo "Done: https://$HOST"
