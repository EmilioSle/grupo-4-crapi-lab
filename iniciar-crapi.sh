#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo="$root/crapi-oficial"
official=https://github.com/OWASP/crAPI.git

for tool in git docker python3; do
    command -v "$tool" >/dev/null || fail "Instala $tool para continuar."
done

[[ -r "$root/commit-crapi.txt" ]] || fail 'Falta commit-crapi.txt.'
commit=$(<"$root/commit-crapi.txt")
commit=${commit%$'\r'}
[[ $commit =~ ^[[:xdigit:]]{40}$ ]] || fail 'Commit inválido en commit-crapi.txt.'
[[ -r "$root/imagenes-crapi.yaml" && -r "$root/V01-solo-https.yaml" ]] ||
    fail 'Faltan los archivos de configuración de Compose.'

engine=$(docker --version) || fail 'No se pudo identificar el motor de contenedores.'
docker compose version >/dev/null || fail 'Se requiere Docker Compose v2 con soporte para !override.'
docker info >/dev/null || fail 'Comprueba que Docker o Podman esté disponible y que tengas acceso.'

if [[ ! -e "$repo" ]]; then
    git clone --branch main --single-branch "$official" "$repo"
fi
[[ -e "$repo/.git" && $(git -C "$repo" remote get-url origin) == "$official" ]] ||
    fail 'crapi-oficial debe ser una copia del repositorio oficial.'
changes=$(git -C "$repo" status --porcelain --untracked-files=no)
[[ -z $changes ]] ||
    fail 'Hay cambios en archivos versionados de crapi-oficial.'
if ! git -C "$repo" cat-file -e "${commit}^{commit}" 2>/dev/null; then
    git -C "$repo" fetch origin "$commit"
fi
git -C "$repo" checkout --detach "$commit"

cd -- "$repo/deploy/docker"
export LISTEN_IP=127.0.0.1
compose=(docker compose -p crapi-grupo4 -f docker-compose.yml
    -f "$root/imagenes-crapi.yaml" -f "$root/V01-solo-https.yaml" --compatibility)

podman_override=
if [[ $engine == 'podman version '* ]]; then
    podman_override=$(mktemp)
    trap 'rm -f -- "$podman_override"' EXIT
fi

"${compose[@]}" config --format json | python3 -c '
import json
import re
import sys

services = json.load(sys.stdin)["services"]
for name, service in services.items():
    if not re.search(r"@sha256:[0-9a-f]{64}$", service.get("image", "")):
        sys.exit(f"Imagen sin digest fijo: {name}")
    for port in service.get("ports", []):
        if port.get("host_ip") != "127.0.0.1":
            sys.exit(f"Puerto publicado fuera de localhost: {name}")
if sys.argv[1]:
    # Podman rootless needs the same OOM adjustment for container exec and health checks.
    with open("/proc/self/oom_score_adj") as inherited:
        score = max(200, int(inherited.read()))
    with open(sys.argv[1], "w") as override:
        json.dump({"services": {name: {"oom_score_adj": score} for name in services}}, override)
' "$podman_override"

if [[ -n $podman_override ]]; then
    compose+=(-f "$podman_override")
fi

"${compose[@]}" pull
if ! "${compose[@]}" up -d --wait --wait-timeout 240; then
    "${compose[@]}" ps -a | tee "$root/estado-crapi.txt"
    fail 'Compose no completó el arranque. Revisa el mensaje anterior y estado-crapi.txt.'
fi
"${compose[@]}" ps | tee "$root/estado-crapi.txt"
printf '\ncrAPI disponible en https://localhost:8443\n'
