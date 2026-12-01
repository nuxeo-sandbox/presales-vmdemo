#!/bin/bash
#
# finish-nuxeo - Finish the setup of a Nuxeo presales instance.
#
# Installed in /usr/local/bin by setup-nuxeo.sh. Run it as the `ubuntu` user,
# once /var/log/nuxeo_install.log ends with "Complete".
#
# It asks for the credentials (secret values are not displayed), writes them in
# the conf files and in .env, logs in to the Nuxeo docker registry, registers
# the instance (CLID), builds the custom image and starts Nuxeo.
#
# It can be run again (for example to change a password): each question shows
# the current value, press Enter to keep it.

set -euo pipefail

COMPOSE_DIR="/home/ubuntu/nuxeo-presales-docker"
CONF_DIR="${COMPOSE_DIR}/conf"
NUXEO_ENV="${COMPOSE_DIR}/.env"
SYSTEM_CONF="${CONF_DIR}/system.conf"
NXAI_CONF="${CONF_DIR}/presales-nxai.conf"
INSTALL_LOG="/var/log/nuxeo_install.log"
DONE_FILE="/home/ubuntu/.finish-nuxeo-done"
REGISTRY="docker-private.packages.nuxeo.com"
MITIGATION_PACKAGE="security-mitigate-nxeng-1102"
PLACEHOLDER="CHANGE_ME"
START_TIMEOUT_SECONDS=900

usage() {
  cat << EOF
Usage: $(basename "$0")

Interactive. Asks for the Studio project/user/token, the ${REGISTRY}
user/token, the WorkMail password and the Content Intelligence client ID/secret,
then registers the instance, builds the Nuxeo image and starts Nuxeo.
Run as the 'ubuntu' user. Can be run again; press Enter to keep a current value.
EOF
}

# ==============================================================================
# Helpers
# ==============================================================================

info() { echo -e "\n\033[1;34m==> $*\033[0m"; }
warn() { echo -e "\033[1;33mWARNING: $*\033[0m" >&2; }
fail() { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }

# Last value of KEY in FILE (empty if absent). In .conf files, backslashes
# escaped by set_value are unescaped, so a value can be read and written back.
get_value() {
  local file="$1" key="$2" value
  value=$(grep -F "${key}=" "${file}" 2>/dev/null | grep -E "^${key//./\\.}=" | tail -n 1 | cut -d '=' -f2- || true)
  if [[ "${file}" == *.conf ]]; then
    value=$(printf '%s' "${value}" | sed 's/\\\\/\\/g')
  fi
  printf '%s\n' "${value}"
}

# Set KEY=VALUE in FILE (replaces the first KEY line, removes duplicates, appends
# if absent). The value goes through the environment, so it is never visible in
# `ps` nor in the shell history. In .conf files (Java properties), backslashes
# are escaped.
set_value() {
  local file="$1" key="$2" value="$3"
  KEY="${key}" VALUE="${value}" python3 - "${file}" << 'PY'
import os
import sys

path = sys.argv[1]
key = os.environ["KEY"]
value = os.environ["VALUE"]
if path.endswith(".conf"):
    value = value.replace("\\", "\\\\")
with open(path) as f:
    lines = f.read().splitlines()
out, done = [], False
for line in lines:
    if line.startswith(key + "="):
        if not done:
            out.append(key + "=" + value)
            done = True
        continue
    out.append(line)
if not done:
    out.append(key + "=" + value)
with open(path, "w") as f:
    f.write("\n".join(out) + "\n")
PY
}

# Remove every KEY line from FILE
delete_key() {
  local file="$1" key="$2"
  KEY="${key}" python3 - "${file}" << 'PY'
import os
import sys

path, key = sys.argv[1], os.environ["KEY"]
with open(path) as f:
    lines = f.read().splitlines()
with open(path, "w") as f:
    f.write("\n".join(l for l in lines if not l.startswith(key + "=")) + "\n")
PY
}

# ask VAR "Label" "current value" [secret]
# Shows the current value (or only whether it is set, for a secret); Enter keeps it.
ask() {
  local var="$1" label="$2" current="$3" secret="${4:-}" shown answer
  if [ -n "${secret}" ]; then
    if [ -z "${current}" ] || [ "${current}" = "${PLACEHOLDER}" ]; then shown="not set"; else shown="set, Enter keeps it"; fi
    read -r -s -p "${label} [${shown}]: " answer
    echo
  else
    read -r -p "${label} [${current}]: " answer
  fi
  printf -v "${var}" '%s' "${answer:-${current}}"
}

# ask_yes_no "Question" default(y|n) -> 0 for yes
ask_yes_no() {
  local question="$1" default="$2" answer
  read -r -p "${question} [$([ "${default}" = "y" ] && echo "Y/n" || echo "y/N")]: " answer
  answer="${answer:-${default}}"
  [[ "${answer}" =~ ^[Yy] ]]
}

# Values written in .env must not break docker compose parsing, nor
# generate_clid.sh (which reads `KEY=value` with `cut -d '=' -f2`)
check_env_value() {
  local label="$1" value="$2"
  if [[ "${value}" =~ [[:space:]\"\'\$\#\\=] ]]; then
    fail "${label} contains a space, a quote, '\$', '#', '=' or '\\': not supported in .env"
  fi
}

compose() {
  docker compose --project-directory "${COMPOSE_DIR}" --file "${COMPOSE_DIR}/docker-compose.yml" --ansi never "$@"
}

# ==============================================================================
# Checks
# ==============================================================================

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

[ "$(id -un)" = "ubuntu" ] || fail "run this script as the 'ubuntu' user (not with sudo)"
[ -f "${NUXEO_ENV}" ] || fail "${NUXEO_ENV} not found: is this a Nuxeo presales instance?"
if ! grep -q "Complete" "${INSTALL_LOG}" 2>/dev/null; then
  fail "the instance install is not finished yet. Wait for 'Complete' in ${INSTALL_LOG} (tail -F ${INSTALL_LOG})"
fi
docker info > /dev/null 2>&1 || fail "cannot use docker (is the ubuntu user in the docker group?)"

cd "${COMPOSE_DIR}"
NUXEO_IMAGE=$(get_value "${NUXEO_ENV}" NUXEO_IMAGE)
FQDN=$(get_value "${NUXEO_ENV}" FQDN)

# ==============================================================================
# Questions
# ==============================================================================

info "Nuxeo Studio"
STUDIO_PROJECT=$(get_value "${NUXEO_ENV}" APPLICATION_NAME)
if [ -z "${STUDIO_PROJECT}" ]; then
  while [ -z "${STUDIO_PROJECT}" ]; do
    read -r -p "Studio project ID (required): " STUDIO_PROJECT
  done
  check_env_value "Studio project" "${STUDIO_PROJECT}"
  NEW_PROJECT="yes"
else
  echo "Studio project: ${STUDIO_PROJECT} (to use another project, edit ${NUXEO_ENV})"
  NEW_PROJECT=""
fi
STUDIO_USERNAME=""
CURRENT_STUDIO_USERNAME=$(get_value "${NUXEO_ENV}" STUDIO_USERNAME)
while [ -z "${STUDIO_USERNAME}" ]; do
  ask STUDIO_USERNAME "Studio user" "${CURRENT_STUDIO_USERNAME}"
done
check_env_value "Studio user" "${STUDIO_USERNAME}"

EXISTING_CLID=$(get_value "${NUXEO_ENV}" NUXEO_CLID)
NEW_CLID="yes"
if [ -n "${EXISTING_CLID}" ]; then
  if ask_yes_no "This instance is already registered (NUXEO_CLID). Register it again?" n; then
    NEW_CLID="yes"
  else
    NEW_CLID=""
  fi
fi
STUDIO_TOKEN=""
if [ -n "${NEW_CLID}" ]; then
  while [ -z "${STUDIO_TOKEN}" ]; do
    ask STUDIO_TOKEN "Studio token (required to register)" "$(get_value "${NUXEO_ENV}" STUDIO_CREDENTIALS)" secret
  done
  check_env_value "Studio token" "${STUDIO_TOKEN}"
fi

info "Docker registry ${REGISTRY}"
echo "User token from packages.nuxeo.com (not saved by this script; docker login stores it in ~/.docker/config.json)."
read -r -p "Token user name (Enter to skip the login): " DOCKER_USER
DOCKER_TOKEN=""
if [ -n "${DOCKER_USER}" ]; then
  while [ -z "${DOCKER_TOKEN}" ]; do
    read -r -s -p "Token pass code: " DOCKER_TOKEN
    echo
  done
fi

info "Mail (WorkMail SMTP, optional)"
ask MAIL_PASS "WorkMail password for $(get_value "${SYSTEM_CONF}" mail.transport.user)" \
  "$(get_value "${SYSTEM_CONF}" mail.transport.password)" secret

CIC_ID=""
CIC_SECRET=""
if [ -f "${NXAI_CONF}" ]; then
  info "Hyland Content Intelligence (optional)"
  ask CIC_ID "Client ID" "$(get_value "${NXAI_CONF}" nuxeo.hyland.cic.enrichment.clientId)"
  ask CIC_SECRET "Client secret" "$(get_value "${NXAI_CONF}" nuxeo.hyland.cic.enrichment.clientSecret)" secret
fi

# ==============================================================================
# Write the values
# ==============================================================================

info "Writing the configuration"
if [ -n "${NEW_PROJECT}" ]; then
  # Same rules as setup-nuxeo.sh: the Studio package is in the image and
  # installed at startup.
  STUDIO_PACKAGE="${STUDIO_PROJECT}-0.0.0-SNAPSHOT"
  set_value "${NUXEO_ENV}" APPLICATION_NAME "${STUDIO_PROJECT}"
  set_value "${NUXEO_ENV}" PROJECT_NAME "$(echo "${STUDIO_PROJECT}" | awk '{print tolower($0)}')"
  set_value "${NUXEO_ENV}" BUILD_PACKAGES "${STUDIO_PACKAGE} $(get_value "${NUXEO_ENV}" BUILD_PACKAGES)"
  set_value "${NUXEO_ENV}" NUXEO_PACKAGES "${STUDIO_PACKAGE}"
fi
set_value "${NUXEO_ENV}" STUDIO_USERNAME "${STUDIO_USERNAME}"
if [ -n "${STUDIO_TOKEN}" ]; then
  set_value "${NUXEO_ENV}" STUDIO_CREDENTIALS "${STUDIO_TOKEN}"
fi
set_value "${SYSTEM_CONF}" mail.transport.password "${MAIL_PASS}"
if [ -f "${NXAI_CONF}" ]; then
  set_value "${NXAI_CONF}" nuxeo.hyland.cic.enrichment.clientId "${CIC_ID}"
  set_value "${NXAI_CONF}" nuxeo.hyland.cic.enrichment.clientSecret "${CIC_SECRET}"
fi
if [[ " $(get_value "${NUXEO_ENV}" BUILD_PACKAGES) " != *" ${MITIGATION_PACKAGE} "* ]]; then
  set_value "${NUXEO_ENV}" BUILD_PACKAGES "$(get_value "${NUXEO_ENV}" BUILD_PACKAGES) ${MITIGATION_PACKAGE}"
  echo "Added ${MITIGATION_PACKAGE} to BUILD_PACKAGES"
fi

# ==============================================================================
# Docker login, image, CLID
# ==============================================================================

if [ -n "${DOCKER_USER}" ]; then
  info "docker login ${REGISTRY}"
  printf '%s' "${DOCKER_TOKEN}" | docker login -u "${DOCKER_USER}" --password-stdin "${REGISTRY}" \
    || fail "docker login failed: check the token user name and pass code"
  unset DOCKER_TOKEN
fi

info "Pulling ${NUXEO_IMAGE}"
if ! docker pull "${NUXEO_IMAGE}"; then
  if docker image inspect "${NUXEO_IMAGE}" > /dev/null 2>&1; then
    warn "pull failed, using the image already on the instance"
  else
    fail "cannot pull ${NUXEO_IMAGE}: run again and enter a valid ${REGISTRY} token"
  fi
fi

if [ -n "${NEW_CLID}" ]; then
  info "Registering the instance (CLID)"
  delete_key "${NUXEO_ENV}" NUXEO_CLID
  set +e
  ./generate_clid.sh
  CLID_STATUS=$?
  set -e
  case "${CLID_STATUS}" in
    0) echo "Registered." ;;
    *)
      # Keep the previous registration if there was one
      if [ -n "${EXISTING_CLID}" ]; then
        set_value "${NUXEO_ENV}" NUXEO_CLID "${EXISTING_CLID}"
        warn "previous NUXEO_CLID restored in ${NUXEO_ENV}"
      fi
      if [ "${CLID_STATUS}" = "2" ]; then
        fail "registration failed: check the Studio user, token and project (the user must have access to it)"
      fi
      fail "registration failed (exit ${CLID_STATUS}): check ${NUXEO_ENV}"
      ;;
  esac
fi

# ==============================================================================
# Build and start
# ==============================================================================

info "Building the Nuxeo image (this takes several minutes)"
make -e -f "${COMPOSE_DIR}/Makefile" COMPOSE_DIR="${COMPOSE_DIR}" build

info "Starting the stack"
compose up --detach mongo opensearch dashboards
# Recreate the Nuxeo container so it uses the new image and the new conf files
compose up --detach --force-recreate nuxeo

info "Waiting for Nuxeo to start (up to $((START_TIMEOUT_SECONDS / 60)) minutes)"
ELAPSED=0
STARTED=""
while [ "${ELAPSED}" -lt "${START_TIMEOUT_SECONDS}" ]; do
  RUNNING_STATUS=$(curl -fsS "http://localhost:8080/nuxeo/runningstatus?info=started" 2>/dev/null || true)
  if [[ "${RUNNING_STATUS}" == *true* ]]; then
    STARTED="yes"
    break
  fi
  printf '.'
  sleep 10
  ELAPSED=$((ELAPSED + 10))
done
echo
if [ -z "${STARTED}" ]; then
  warn "Nuxeo is not started after $((START_TIMEOUT_SECONDS / 60)) minutes. Check the logs: nxl (or: stack logs SERVICE=nuxeo)"
else
  echo "Nuxeo is started."
  MP_LIST=$(compose exec -T nuxeo nuxeoctl mp-list 2>/dev/null || true)
  if grep -Eq "started.*${MITIGATION_PACKAGE}" <<< "${MP_LIST}"; then
    echo "${MITIGATION_PACKAGE}: started"
  else
    warn "${MITIGATION_PACKAGE} is NOT started. Check 'nxctl-mp-list' before giving access to anyone"
  fi
fi

# ==============================================================================
# Clean up
# ==============================================================================

echo
echo "The Studio token is only needed to register the instance, and the registry"
echo "login only to pull images or rebuild. Nuxeo keeps running without them (Studio"
echo "hot reload and 'nx new' included); run finish-nuxeo again when you need them"
echo "(new registration, new Nuxeo image, change of BUILD_PACKAGES)."
if ask_yes_no "Remove the Studio token from .env and log out of ${REGISTRY}?" y; then
  set_value "${NUXEO_ENV}" STUDIO_CREDENTIALS ""
  docker logout "${REGISTRY}" > /dev/null 2>&1 || true
  echo "Done."
fi

touch "${DONE_FILE}"

# ==============================================================================
# Summary
# ==============================================================================

info "Summary"
echo "URL:        https://${FQDN}/nuxeo"
echo "Dashboards: see ~/dashboards-password"
if [ "$(get_value "${SYSTEM_CONF}" mail.transport.password)" = "${PLACEHOLDER}" ]; then
  echo "Mail:       not configured (WorkMail password not set)"
fi
if [ -f "${NXAI_CONF}" ] && [ "$(get_value "${NXAI_CONF}" nuxeo.hyland.cic.enrichment.clientSecret)" = "${PLACEHOLDER}" ]; then
  echo "CIC:        not configured (client ID/secret not set)"
fi
echo
echo "Next:"
echo "  - Log in as Administrator: the default password must NOT work (set it in the Studio project)."
echo "    If Administrator/Administrator works, change it right now."
echo "  - Ports 80/443 are closed: allow your IP on 443 in the security group of this instance."
echo "  - No certificate yet? From your computer: nxpcert.sh $(echo "${FQDN}" | cut -d '.' -f1)"
echo
echo "Later:"
echo "  - Studio changes: Hot Reload, as usual (new Studio dependencies: nx new)."
echo "  - Change a credential (WorkMail, CIC...): edit ${CONF_DIR}/<file>.conf, then 'nx new'"
echo "    (a restart is not enough: the conf files are only read when the container is created)."
