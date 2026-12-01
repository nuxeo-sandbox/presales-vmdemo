#!/bin/bash

# Installation can take time.
# You can tail -F /var/log/nev_install.log to see basic install progress
# You can tail -F /var/log/syslog to see the full startup and check for errors

# This script does not read any shared credential and does not pull nor start
# NEV (private images). Then:
#   1. From your computer: `nxpcert.sh <dnsName>` gets the TLS certificate.
#   2. On the instance: `finish-nev` logs in to the NEV registry, pulls and
#      starts NEV.

source /etc/profile.d/load_env.sh

# Variables for installation
INSTALL_LOG="/var/log/nev_install.log"
LOG_PREFIX="NPIS:"

COMPOSE_REPO="https://github.com/nuxeo-sandbox/nuxeo-presales-nev"
COMPOSE_DIR="/home/ubuntu/nuxeo-presales-nev"
NEV_ENV="${COMPOSE_DIR}/.env"
VMDEMO_RAW="https://raw.githubusercontent.com/nuxeo-sandbox/presales-vmdemo/${NEV_BRANCH:-master}/aws/ec2-scripts"

# Start of installation script
echo "Nuxeo Presales Installation Script (NPIS): Starting [${STACK_ID}]" > ${INSTALL_LOG}

# Check DNS name
if [ -z "${DNS_NAME}" ]; then
  echo "ERROR: DNS name is not set, aborting installation" | tee -a ${INSTALL_LOG}
  exit 1
fi

# Fully qualified domain name
FQDN="${DNS_NAME}.cloud.nuxeo.com"

# Set the hostname & domain
hostnamectl set-hostname "${DNS_NAME}"
echo "Domains=cloud.nuxeo.com" >> /etc/systemd/resolved.conf

#== Install NEV Tooling ========================================================
echo "${LOG_PREFIX} Install NEV Tooling" | tee -a ${INSTALL_LOG}

# Make directories and clone compose stack
mkdir -p ${COMPOSE_DIR}
git clone ${COMPOSE_REPO} ${COMPOSE_DIR}

#== Install NEV ================================================================
echo "${LOG_PREFIX} Install NEV" | tee -a ${INSTALL_LOG}

# Home required by 'docker'
export HOME="/home/ubuntu"

# Check if NUXEO_SECRET is a SecretsManager ARN
# If so, retrieve secret and set to NUXEO_SECRET
if [[ "$NUXEO_SECRET" == *"aws:secretsmanager"* ]]; then
  NUXEO_SECRET=$(aws --region ${REGION} secretsmanager get-secret-value --secret-id ${NUXEO_SECRET} --query SecretString --output text | jq -r .password)
fi

# Set working environment
cat << EOF > ${NEV_ENV}
# NEV Version
ENV_NEV_VERSION=${NEV_VERSION}
# Nuxeo Server URL
ENV_NUXEO_URL=${NUXEO_URL}
# Nuxeo Server Oauth token
ENV_NUXEO_SECRET=${NUXEO_SECRET}
EOF
chmod 600 ${NEV_ENV}

# Add finish-nev script (same branch as this script)
curl -fsSL ${VMDEMO_RAW}/finish-nev.sh -o /tmp/finish-nev
chmod 755 /tmp/finish-nev
mv /tmp/finish-nev /usr/local/bin/finish-nev
if [ ! -s /usr/local/bin/finish-nev ]; then
  echo "${LOG_PREFIX} ERROR: could not download finish-nev from ${VMDEMO_RAW}" | tee -a ${INSTALL_LOG}
fi

# Fix up permissions
mkdir -p ${HOME}/.docker
chown -R ubuntu:ubuntu ${COMPOSE_DIR} ${HOME}/.docker

# NEV images are private: `finish-nev` logs in, pulls and starts them.
echo "${LOG_PREFIX} NEV images not pulled: run finish-nev on the instance" | tee -a ${INSTALL_LOG}

echo "${LOG_PREFIX} Install Misc." | tee -a ${INSTALL_LOG}
# Update some defaults
update-alternatives --set editor /usr/bin/vim.basic

# Configure reverse-proxy
echo "${LOG_PREFIX} Configure reverse-proxy" | tee -a ${INSTALL_LOG}

cat << EOF > /etc/apache2/sites-available/nev.conf
<VirtualHost _default_:80>
    ServerName  ${FQDN}
    CustomLog /var/log/apache2/nev_access.log combined
    ErrorLog /var/log/apache2/nev_error.log
    Redirect permanent / https://${FQDN}/
</VirtualHost>

<VirtualHost _default_:443 >

    ServerName  ${FQDN}

    CustomLog /var/log/apache2/nev_access.log combined
    ErrorLog /var/log/apache2/nev_error.log

    DocumentRoot /var/www

    ProxyRequests   Off
     <Proxy * >
        Order allow,deny
        Allow from all
     </Proxy>

    RewriteEngine   On

    ProxyPass           /            http://localhost:8080/
    ProxyPreserveHost   On

    RequestHeader set "X-Forwarded-Proto" expr=%{REQUEST_SCHEME}
    RequestHeader set "X-Forwarded-SSL" expr=%{HTTPS}

</VirtualHost>
EOF

a2enmod proxy proxy_http rewrite ssl headers
a2dissite 000-default
a2ensite nev

apache2ctl -k graceful

# Restart apache
echo "Restarting Apache"
systemctl restart apache2

# No certificate here: ports 80/443 are closed. From your computer, run
# `nxpcert.sh <dnsName>`: it opens port 80 for the time certbot needs, then
# closes it.
echo "${LOG_PREFIX} TLS certificate: run nxpcert.sh ${DNS_NAME} from your computer" | tee -a ${INSTALL_LOG}

# Login message: what is left to do on this instance
cat << 'EOF' > /usr/local/bin/nx-setup-status
#!/bin/bash
# Shows what is left to do on this instance (called from ~/.profile).
source /etc/profile.d/load_env.sh
FQDN="${DNS_NAME}.cloud.nuxeo.com"
END_DATE=$(timeout 5 openssl s_client -connect 127.0.0.1:443 -servername "${FQDN}" </dev/null 2>/dev/null \
  | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
echo
if [ -z "${END_DATE}" ]; then
  echo "TLS certificate: none yet. From your computer, run: nxpcert.sh ${DNS_NAME}"
else
  DAYS=$(( ($(date -d "${END_DATE}" +%s) - $(date +%s)) / 86400 ))
  if [ "${DAYS}" -lt 30 ]; then
    echo "TLS certificate: expires in ${DAYS} days (${END_DATE}). From your computer, run: nxpcert.sh ${DNS_NAME}"
  else
    echo "TLS certificate: valid until ${END_DATE} (${DAYS} days)"
  fi
fi
if [ ! -f /home/ubuntu/.finish-nev-done ]; then
  echo "NEV is not set up yet: run finish-nev"
fi
echo
EOF
chmod 755 /usr/local/bin/nx-setup-status

echo "${LOG_PREFIX} Setup profile, ubuntu, etc." | tee -a ${INSTALL_LOG}

#set up ubuntu user
cat << EOF >> /home/ubuntu/.profile
export TERM="xterm-color"
export PS1='\[\e[0;33m\]\u\[\e[0m\]@\[\e[0;32m\]\h\[\e[0m\]:\[\e[0;34m\]\w\[\e[0m\]\$ '
export COMPOSE_DIR=${COMPOSE_DIR}
alias dir='ls -alFGh'
alias hs='history'
alias mytail='nevlogs'
alias mydu='du -sh */'

# Add stack management and QOL aliases
source ${COMPOSE_DIR}/aliases.sh

# Override some of the above for AWS usage
alias nev='make -e -f ${COMPOSE_DIR}/Makefile'

figlet $FQDN
nx-setup-status
EOF

# Set up vim for ubuntu user
cat << EOF > /home/ubuntu/.vimrc
" Set the filetype based on the file's extension, but only if
" 'filetype' has not already been set
au BufRead,BufNewFile *.conf setfiletype conf
EOF

echo "${LOG_PREFIX} Complete" | tee -a ${INSTALL_LOG}
