#!/bin/bash
# Tests what the VPS serves: runs the fetcher's own script (deploy/compose.yml, configs: fetch) in its
# own image, with a throwaway key, against a copy signed as construir.sh signs it and against copies
# somebody changed. Only what the key signed, whole, may be served. Needs docker, gpg and git.
set -euo pipefail
cd "$(dirname "$0")/.."

config() {  # config <name>: the content of that config of compose.yml, as Compose writes it
  awk -v name="  $1:" '
    $0 == name { on = 1; next }
    on && /^    content: \|$/ { text = 1; next }
    text && !/^      / && !/^$/ { exit }
    text { sub(/^      /, ""); print }' deploy/compose.yml | sed 's/\$\$/$/g'
}
cmp <(config key) site/facchini.asc || { echo "the key of deploy/compose.yml is not site/facchini.asc" >&2; exit 1; }
echo "ok: deploy/compose.yml has the key of site/facchini.asc"

W=$(mktemp -d)
name=fetch-test-$$
finish() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  rm -r "$W"
}
trap finish EXIT
image=$(sed -n '/^  fetcher:/,/^  web:/s/^ *image: *//p' deploy/compose.yml)
config fetch >"$W/fetch.sh"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
keys() {  # keys <folder>: a new throwaway key there
  mkdir -m 700 "$W/$1"
  gpg --homedir "$W/$1" --batch --quiet --passphrase '' --quick-generate-key "$1@example.com" rsa3072 sign never 2>/dev/null
}
keys owner
keys other
gpg --homedir "$W/owner" --batch --armor --export >"$W/key.asc"
git init -q --bare -b publicado "$W/repo.git"

new() {  # new <text>: the files of a new copy, signed by the owner's key
  rm -rf "$W/site"
  mkdir -p "$W/site/kaladrius/deb"
  echo "$1" >"$W/site/index.html"
  echo "deb $1" >"$W/site/kaladrius/deb/a file.deb"
  sign owner
}
sign() {  # sign <key>: as construir.sh
  (
    cd "$W/site"
    rm -f SHA256SUMS SHA256SUMS.asc
    find . -type f -print0 | sort -z | xargs -0 sha256sum >../SHA256SUMS.tmp
    mv ../SHA256SUMS.tmp SHA256SUMS
    gpg --homedir "$W/$1" --batch --quiet --armor --detach-sign -o SHA256SUMS.asc SHA256SUMS
  )
}
push() {  # the copy replaces the branch, as publish.yml does; its commit in $commit
  rm -rf "$W/site/.git"
  git -C "$W/site" init -q -b publicado
  git -C "$W/site" add -A
  git -C "$W/site" -c user.name=t -c user.email=t@example.com commit -q -m copy
  git -C "$W/site" push -q --force "$W/repo.git" publicado
  commit=$(git -C "$W/site" rev-parse HEAD)
  rm -rf "$W/site/.git"
}
served() { docker exec "$name" cat /srv/packages/current/index.html 2>/dev/null || true; }
logged() {  # logged <word>: the fetcher said that word of $commit, within a minute
  local line
  for _ in $(seq 1 120); do
    line=$(docker logs "$name" 2>&1 | grep " $1 " | tail -1 || true)
    line=${line##* "$1" }
    line=${line%%[: ]*}
    [ -n "$line" ] && [[ "$commit" == "$line"* ]] && return 0
    sleep 0.5
  done
  docker logs "$name" >&2
  return 1
}
good=""
accepted() {  # accepted <what>: it is served
  push
  logged published || { echo "FAILED, not served: $1" >&2; exit 1; }
  good=$(cat "$W/site/index.html")
  [ "$(served)" = "$good" ] || { echo "FAILED, something else is served: $1" >&2; exit 1; }
  echo "ok, served: $1"
}
refused() {  # refused <what>: the copy before it stays
  push
  logged REFUSED || { echo "FAILED, not refused: $1" >&2; exit 1; }
  [ "$(served)" = "$good" ] || { echo "FAILED, served: $1" >&2; exit 1; }
  echo "ok, refused: $1"
}

new one
push
docker run -d --name "$name" -e REPOSITORY=/repo.git -e BRANCH=publicado -e FETCH_EVERY=1 -e REFUSED_EVERY=10 \
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e 'GIT_CONFIG_VALUE_0=*' \
  -v "$W/repo.git:/repo.git:ro" -v "$W/fetch.sh:/fetch.sh:ro" -v "$W/key.asc:/facchini.asc:ro" \
  "$image" sh /fetch.sh >/dev/null
accepted "signed by the key"

new two; rm "$W/site/SHA256SUMS" "$W/site/SHA256SUMS.asc"
refused "no signature"
new two; rm "$W/site/SHA256SUMS.asc"
refused "the list without its signature"
new two; echo changed >"$W/site/index.html"
refused "a file changed after signing"
new two; echo extra >"$W/site/kaladrius/extra.deb"
refused "a file that is not in the list"
new two; echo extra >"$W/site/.hidden"
refused "a hidden file that is not in the list"
new two; rm "$W/site/kaladrius/deb/a file.deb"
refused "a file of the list missing"
new two; ln -s /etc/passwd "$W/site/link"
refused "a link"
new two; echo 'index.html export-ignore' >"$W/site/.gitattributes"; sign owner
refused "a file dropped by .gitattributes"
new two; sign other
refused "signed by another key"
new two; cp "$W/site/SHA256SUMS.asc" "$W/old.asc"; echo three >"$W/site/index.html"; sign owner; cp "$W/old.asc" "$W/site/SHA256SUMS.asc"
refused "the signature of another list"
times() { docker logs "$name" 2>&1 | grep -c " REFUSED ${commit:0:7}"; }
sleep 5
[ "$(times)" = 1 ] || { echo "FAILED, checked again on every round: a refused copy" >&2; exit 1; }
for _ in $(seq 1 60); do
  [ "$(times)" = 1 ] || break
  sleep 0.5
done
[ "$(times)" = 2 ] || { echo "FAILED, not checked again later: a refused copy" >&2; exit 1; }
[ "$(served)" = "$good" ] || { echo "FAILED, served: a copy refused twice" >&2; exit 1; }
echo "ok: a refused copy is checked again only after REFUSED_EVERY"
new four
accepted "signed by the key, after the refused ones"
echo "All passed."
