#!/bin/bash
#
# finish-nev - Finish the setup of a NEV (Nuxeo Enhanced Viewer) presales instance.
#
# Installed in /usr/local/bin by setup-nev.sh. Run it as the `ubuntu` user,
# once /var/log/nev_install.log ends with "Complete".
#
# It asks for a user token of the NEV docker registry (the pass code is not
# displayed), logs in, pulls the NEV images and starts NEV. Can be run again
# (for example to pull new images).

set -euo pipefail

COMPOSE_DIR="/home/ubuntu/nuxeo-presales-nev"
NEV_ENV="${COMPOSE_DIR}/.env"
INSTALL_LOG="/var/log/nev_install.log"
DONE_FILE="/home/ubuntu/.finish-nev-done"
REGISTRY="docker-arender.packages.nuxeo.com"
START_TIMEOUT_SECONDS=300

info() { echo -e "\n\033[1;34m==> $*\033[0m"; }
warn() { echo -e "\033[1;33mWARNING: $*\033[0m" >&2; }
fail() { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }

# ask_yes_no "Question" default(y|n) -> 0 for yes
ask_yes_no() {
  local question="$1" default="$2" answer
  read -r -p "${question} [$([ "${default}" = "y" ] && echo "Y/n" || echo "y/N")]: " answer
  answer="${answer:-${default}}"
  [[ "${answer}" =~ ^[Yy] ]]
}

compose() {
  docker compose --project-directory "${COMPOSE_DIR}" --file "${COMPOSE_DIR}/docker-compose.yml" --ansi never "$@"
}

# ==============================================================================
# Checks
# ==============================================================================

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "Usage: $(basename "$0")"
  echo
  echo "Interactive. Asks for a ${REGISTRY} user token, then pulls and starts NEV."
  echo "Run as the 'ubuntu' user. Can be run again."
  exit 0
fi

[ "$(id -un)" = "ubuntu" ] || fail "run this script as the 'ubuntu' user (not with sudo)"
[ -f "${NEV_ENV}" ] || fail "${NEV_ENV} not found: is this a NEV presales instance?"
if ! grep -q "Complete" "${INSTALL_LOG}" 2>/dev/null; then
  fail "the instance install is not finished yet. Wait for 'Complete' in ${INSTALL_LOG} (tail -F ${INSTALL_LOG})"
fi
docker info > /dev/null 2>&1 || fail "cannot use docker (is the ubuntu user in the docker group?)"

# ==============================================================================
# Docker login, pull, start
# ==============================================================================

info "Docker registry ${REGISTRY}"
echo "User token from packages.nuxeo.com (not saved by this script; docker login stores it in ~/.docker/config.json)."
read -r -p "Token user name (Enter to skip the login): " DOCKER_USER
if [ -n "${DOCKER_USER}" ]; then
  DOCKER_TOKEN=""
  while [ -z "${DOCKER_TOKEN}" ]; do
    read -r -s -p "Token pass code: " DOCKER_TOKEN
    echo
  done
  printf '%s' "${DOCKER_TOKEN}" | docker login -u "${DOCKER_USER}" --password-stdin "${REGISTRY}" \
    || fail "docker login failed: check the token user name and pass code"
  unset DOCKER_TOKEN
fi

info "Pulling the NEV images"
if ! compose pull; then
  warn "pull failed (expired or missing login?); trying to start with the images already on the instance"
fi

info "Starting NEV"
compose up --detach || fail "cannot start NEV: run again and enter a valid ${REGISTRY} token"

info "Waiting for NEV to answer (up to $((START_TIMEOUT_SECONDS / 60)) minutes)"
ELAPSED=0
STARTED=""
while [ "${ELAPSED}" -lt "${START_TIMEOUT_SECONDS}" ]; do
  HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/ 2>/dev/null || true)
  if [ -n "${HTTP_CODE}" ] && [ "${HTTP_CODE}" != "000" ]; then
    STARTED="yes"
    break
  fi
  printf '.'
  sleep 10
  ELAPSED=$((ELAPSED + 10))
done
echo
if [ -n "${STARTED}" ]; then
  echo "NEV answers (HTTP ${HTTP_CODE})."
else
  warn "NEV does not answer yet. Check the logs: nevlogs"
fi

# ==============================================================================
# Clean up
# ==============================================================================

echo
echo "The registry login is only needed to pull images. NEV keeps running without it;"
echo "run finish-nev again to pull new images."
if ask_yes_no "Log out of ${REGISTRY}?" y; then
  docker logout "${REGISTRY}" > /dev/null 2>&1 || true
  echo "Done."
fi

touch "${DONE_FILE}"

source /etc/profile.d/load_env.sh
info "Summary"
echo "NEV URL:   https://${DNS_NAME}.cloud.nuxeo.com"
echo "Nuxeo URL: $(grep '^ENV_NUXEO_URL=' "${NEV_ENV}" | cut -d '=' -f2-)"
echo
echo "Next:"
echo "  - Ports 80/443 are closed: allow your IP on 443 in the security group of this instance"
echo "    (the browser opens NEV directly)."
echo "  - No certificate yet? From your computer: nxpcert.sh ${DNS_NAME}"
