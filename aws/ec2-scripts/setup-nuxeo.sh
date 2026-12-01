#!/bin/bash

# Installation can take time.
# You can tail -F /var/log/nuxeo_install.log to see basic install progress
# You can tail -F /var/log/syslog to see the full startup and check for errors

# Environment variables are passed via the CloudFormation template at
# Resources.NuxeoInstance.Properties.UserData["Fn::Base64"]["Fn::Sub"]

# This script does not read any shared credential. It prepares the instance
# (Apache, conf files with placeholders, MongoDB, OpenSearch, Dashboards) but
# does not build nor start Nuxeo. Then:
#   1. From your computer: `nxpcert.sh <dnsName>` gets the TLS certificate.
#   2. On the instance: `finish-nuxeo` asks for the credentials, then
#      registers, builds and starts Nuxeo.

source /etc/profile.d/load_env.sh

# Variables for this script
INSTALL_LOG="/var/log/nuxeo_install.log"
LOG_PREFIX="NPIS:"

COMPOSE_REPO="https://github.com/nuxeo-sandbox/nuxeo-presales-docker"
COMPOSE_DIR="/home/ubuntu/nuxeo-presales-docker"
CONF_DIR="${COMPOSE_DIR}/conf"
NUXEO_ENV="${COMPOSE_DIR}/.env"
NUXEO_IMAGE="docker-private.packages.nuxeo.com/nuxeo/nuxeo:${NUXEO_VERSION}"
TMP_DIR="/tmp/nuxeo"
VMDEMO_RAW="https://raw.githubusercontent.com/nuxeo-sandbox/presales-vmdemo/${NX_BRANCH:-master}/aws/ec2-scripts"

# Value written where a credential is expected; `finish-nuxeo` replaces it.
PLACEHOLDER="CHANGE_ME"

# Mitigation package, always added to the custom image
MITIGATION_PACKAGE="security-mitigate-nxeng-1102"

# Variables for `.env`
STUDIO_USERNAME="nuxeo_presales"
TEMPLATES="default,mongodb"
MONGO_VERSION="8.0"
OPENSEARCH_VERSION="2"
OPENSEARCH_IMAGE="opensearchproject/opensearch:"${OPENSEARCH_VERSION}
OPENSEARCH_DASHBOARDS_IMAGE="opensearchproject/opensearch-dashboards:"${OPENSEARCH_VERSION}

# Start of installation steps
echo "Nuxeo Presales Installation Script (NPIS): Starting [${STACK_ID}]" > ${INSTALL_LOG}

# set memory settings
# https://docs.opensearch.org/2.19/install-and-configure/install-opensearch/index/#important-settings
# https://www.mongodb.com/docs/manual/administration/production-checklist-operations/#linux
echo "vm.max_map_count=262144" >> /etc/sysctl.conf && sysctl -p

# Check DNS name
if [ -z "${DNS_NAME}" ]; then
  echo "ERROR: DNS name is not set, aborting installation" | tee -a ${INSTALL_LOG}
  exit 1
fi

# Fully qualified domain name
FQDN="${DNS_NAME}.cloud.nuxeo.com"

# TEMP: Install uuid
apt-get -q -y install uuid

# Set the hostname & domain
hostnamectl set-hostname "${DNS_NAME}"
echo "Domains=cloud.nuxeo.com" >> /etc/systemd/resolved.conf

# Install Nuxeo
echo "${LOG_PREFIX} Install Nuxeo" | tee -a ${INSTALL_LOG}

# Make directories and clone compose stack
mkdir -p ${COMPOSE_DIR} ${NUXEO_DATA_DIR} ${NUXEO_LOG_DIR} ${TMP_DIR}
git clone -b ${PRESALES_DOCKER_BRANCH} ${COMPOSE_REPO} ${COMPOSE_DIR}
mkdir -p ${CONF_DIR}
echo "${LOG_PREFIX} Install Nuxeo => DONE" | tee -a ${INSTALL_LOG}

echo "${LOG_PREFIX} Configure Nuxeo" | tee -a ${INSTALL_LOG}

# Copy default conf.d files
cp ${COMPOSE_DIR}/conf.d/* ${CONF_DIR}

# Credentials (WorkMail, Content Intelligence) are not read from AWS: the conf
# files get ${PLACEHOLDER}, replaced on the instance by `finish-nuxeo`.

# Handle S3 as needed
if [[ "${S3BUCKET}" == "Create" ]]; then
  S3_BUCKET="${RESOURCE_PREFIX}-bucket"
  S3_PREFIX="binary_store/"
  S3_UPLOAD_PREFIX="upload/"
  S3_UPLOAD_TRANSIENT_PREFIX="upload_transient/"
elif [[ "${S3BUCKET}" == "Shared" ]]; then
  S3_BUCKET="${REGION}-demo-bucket"
  S3_PREFIX="${RESOURCE_PREFIX}/binary_store/"
  S3_UPLOAD_PREFIX="${RESOURCE_PREFIX}/upload/"
  S3_UPLOAD_TRANSIENT_PREFIX="${RESOURCE_PREFIX}/upload_transient/"
fi

# Only emit S3 storage configuration when a bucket is in use
S3_CONFIG=""
if [[ -n "${S3_BUCKET}" ]]; then
  S3_CONFIG=$(cat << EOF
# S3 Configuration
nuxeo.s3storage.useDirectUpload=true
nuxeo.s3storage.s3DirectUpload.bucket_prefix=${S3_UPLOAD_TRANSIENT_PREFIX}

nuxeo.s3storage.directdownload.expire=3600
nuxeo.s3storage.directdownload=true

nuxeo.s3storage.bucket=${S3_BUCKET}
nuxeo.s3storage.bucket_prefix=${S3_PREFIX}
nuxeo.s3storage.region=${REGION}
nuxeo.s3storage.transient.roleArn=${UPLOAD_ROLE_ARN}
nuxeo.s3storage.transient.bucket=${S3_BUCKET}
nuxeo.s3storage.transient.bucket_prefix=${S3_UPLOAD_PREFIX}
EOF
)
fi

# Write system configuration

# This is required for WOPI
JWT_SECRET=`uuid`

cat << EOF > ${CONF_DIR}/system.conf
# Host Configuration
session.timeout=600
nuxeo.url=https://${FQDN}/nuxeo

# Templates
nuxeo.append.templates.system=${TEMPLATES}

# CORS Configuration (used with AI, Salesforce, others)
#nuxeo.cors.urls=
#nuxeo.server.coookies.sameSite=none

# Webui
nuxeo.selection.selectAllEnabled=true
nuxeo.analytics.documentDistribution.disableThreshold=10000

# Mail Configuration
# Password: set with `finish-nuxeo`
mail.transport.password=${PLACEHOLDER}
mail.transport.host=smtp.mail.us-east-1.awsapps.com
mail.transport.port=465
mail.transport.user=no-reply@nuxeo-demo.awsapps.com
mail.transport.auth=true
mail.from=no-reply@nuxeo-demo.awsapps.com
mail.smtp.ssl.enable=true
mail.transport.protocol=smtps
mail.transport.ssl.protocol=TLSv1.2
nuxeo.notification.eMailSubjectPrefix=[Nuxeo]

${S3_CONFIG}

# WOPI Configuration
nuxeo.wopi.discoveryURL=https://onenote.officeapps.live.com/hosting/discovery
nuxeo.wopi.baseURL=https://wopi.nuxeocloud.com/${FQDN}/nuxeo/
# JWT token is required for WOPI
nuxeo.jwt.secret=${JWT_SECRET}
EOF

# AI enrichment configuration for the presales-nxai multi-layer project.
cat << EOF > ${CONF_DIR}/presales-nxai.conf
# Settings for presales-nxai
# Automatic enrichment of File, Picture, and Video using Hyland Content
# Intelligence and AWS Rekognition

# Nuxeo AI Content Intelligence Config
nuxeo.hyland.cic.contextEnrichment.baseUrl=https://knowledge-enrichment.ai.experience.hyland.com/latest/api/context-enrichment
nuxeo.hyland.cic.auth.baseUrl=https://auth.iam.experience.hyland.com/idp
# Client ID and secret: set with `finish-nuxeo`
nuxeo.hyland.cic.enrichment.clientId=${PLACEHOLDER}
nuxeo.hyland.cic.enrichment.clientSecret=${PLACEHOLDER}
nuxeo.ai.contentintelligence.enabled=true
nuxeo.ai.contentintelligence.documents.enabled=true

# Nuxeo AI AWS Config
nuxeo.ai.aws.rekognition.role.arn=${REKOGNITION_ROLE_ARN}
nuxeo.enrichment.aws.sns.topic.arn=${SNS_TOPIC_ARN}
nuxeo.enrichment.aws.transcribe.enabled=true
nuxeo.enrichment.aws.images=false
nuxeo.enrichment.aws.video=true
#nuxeo.enrichment.aws.text=true
#nuxeo.enrichment.aws.document.text=true
#nuxeo.enrichment.aws.document.analyze=true

# Nuxeo AI Base Config
nuxeo.enrichment.save.facets=true
nuxeo.enrichment.save.tags=false
nuxeo.enrichment.raiseEvent=true
nuxeo.ai.video.enabled=true
nuxeo.ai.images.enabled=true
EOF

# NEV setup
# If not creating NEV stack, then no need for the ARender Addon
if [[ ${MAKE_NEV} == "false" ]]
then
  unset ARENDER_ADDON
fi

# If NUXEO_SECRET was created, then create arender.conf
# Else, add commented out arender fields to system.conf
if [[ ${MAKE_NEV} == "true" ]]
then
  NUXEO_SECRET=$(aws --region ${REGION} secretsmanager get-secret-value --secret-id ${NUXEO_SECRET} --query SecretString --output text | jq -r .password)
  cat << EOF > ${CONF_DIR}/arender.conf
# ARender Configuration
arender.server.previewer.host=https://${DNS_NAME}-nev.cloud.nuxeo.com
nuxeo.arender.oauth2.client.create=true
nuxeo.arender.oauth2.client.id=arender
nuxeo.arender.oauth2.client.secret=${NUXEO_SECRET}
nuxeo.arender.oauth2.client.redirectURI=/login/oauth2/code/nuxeo

EOF
else
  cat << EOF >> ${CONF_DIR}/system.conf
# ARender Configuration
# arender.server.previewer.host=https://arender-my-super-demo-nev.cloud.nuxeo.com
# nuxeo.arender.oauth2.client.create=true
# nuxeo.arender.oauth2.client.id=arender
# nuxeo.arender.oauth2.client.secret=<auto-created, but it must match what you entered above>
# nuxeo.arender.oauth2.client.redirectURI=/login/oauth2/code/nuxeo

EOF
fi


# Prepare the Studio project and the .env file (no credential: see `finish-nuxeo`)
echo "$(date) Configure Studio Project [${NX_STUDIO}]" | tee -a ${INSTALL_LOG}

# Home required by 'docker'
export HOME="/home/ubuntu"

STUDIO_PACKAGE=""
if [ -z "${NX_STUDIO_VER}" ]; then
  NX_STUDIO_VER="0.0.0-SNAPSHOT"
fi
if [ -n "${NX_STUDIO}" ]; then
  STUDIO_PACKAGE="${NX_STUDIO}-${NX_STUDIO_VER}"
fi
PROJECT_NAME=$(echo "${NX_STUDIO}" | awk '{print tolower($0)}')

# Set up .env file

# Make sure we always have a UI installed
AUTO_PACKAGES="nuxeo-web-ui"
# Auto install Nuxeo Explorer because the website is often unusable
AUTO_PACKAGES="${AUTO_PACKAGES} platform-explorer"
# Auto install Nuxeo API Playground for easier API testing
AUTO_PACKAGES="${AUTO_PACKAGES} nuxeo-api-playground"
# Auto install Nuxeo Admin Console for easier administration
AUTO_PACKAGES="${AUTO_PACKAGES} nuxeo-admin-console"
# Auto install OpenSearch 2.x search client
AUTO_PACKAGES="${AUTO_PACKAGES} nuxeo-search-client-opensearch2"
# Auto install OpenSearch 2.x audit client
AUTO_PACKAGES="${AUTO_PACKAGES} nuxeo-audit-opensearch2"
# Always install the security mitigation package
AUTO_PACKAGES="${AUTO_PACKAGES} ${MITIGATION_PACKAGE}"
# Make sure to install S3 plugin if needed
if [[ "${S3BUCKET}" == "Create" || "${S3BUCKET}" == "Shared" ]]; then
  AUTO_PACKAGES="${AUTO_PACKAGES} amazon-s3-online-storage"
fi

# In AWS we default to baking the packages into the image
ENV_BUILD_PACKAGES="${STUDIO_PACKAGE} ${AUTO_PACKAGES} ${ARENDER_ADDON} ${NUXEO_PACKAGES}"
ENV_NUXEO_PACKAGES="${STUDIO_PACKAGE}"

# STUDIO_CREDENTIALS is left empty: `finish-nuxeo` sets it (generate_clid.sh
# refuses to run while it is empty).
cat << EOF > ${NUXEO_ENV}
APPLICATION_NAME=${NX_STUDIO}
PROJECT_NAME=${PROJECT_NAME}

NUXEO_IMAGE=${NUXEO_IMAGE}

JAVA_OPTS=-agentlib:jdwp=transport=dt_socket,server=y,suspend=n,address=*:8787

CONNECT_URL=https://connect.nuxeo.com/nuxeo/site/

NUXEO_DEV=true
NUXEO_PORT=8080

# These packages will be included in the custom image build
BUILD_PACKAGES=${ENV_BUILD_PACKAGES}

# These packages will be installed at startup
NUXEO_PACKAGES=${ENV_NUXEO_PACKAGES}

INSTALL_RPM=${INSTALL_RPM}

MONGO_VERSION=${MONGO_VERSION}
OPENSEARCH_IMAGE=${OPENSEARCH_IMAGE}
OPENSEARCH_DASHBOARDS_IMAGE=${OPENSEARCH_DASHBOARDS_IMAGE}

FQDN=${FQDN}
STUDIO_USERNAME=${STUDIO_USERNAME}
STUDIO_CREDENTIALS=
EOF
chmod 600 ${NUXEO_ENV}

# Make env not as hidden
ln -s ${NUXEO_ENV} ${COMPOSE_DIR}/env

DOCKERFILE="build_nuxeo/Dockerfile"

# Add newDNS and finish-nuxeo scripts (same branch as this script)
curl -fsSL ${VMDEMO_RAW}/newDNS.sh -o ${TMP_DIR}/newDNS.sh
chmod +x ${TMP_DIR}/newDNS.sh
mv ${TMP_DIR}/newDNS.sh /usr/local/sbin/newDNS.sh

curl -fsSL ${VMDEMO_RAW}/finish-nuxeo.sh -o ${TMP_DIR}/finish-nuxeo
chmod 755 ${TMP_DIR}/finish-nuxeo
mv ${TMP_DIR}/finish-nuxeo /usr/local/bin/finish-nuxeo
if [ ! -s /usr/local/bin/finish-nuxeo ]; then
  echo "${LOG_PREFIX} ERROR: could not download finish-nuxeo from ${VMDEMO_RAW}" | tee -a ${INSTALL_LOG}
fi

# Make the `init` folder writable by the container user so it can copy the
# server's default log4j2.xml out to the host.
chmod 777 ${COMPOSE_DIR}/init

# Start the services that need no credential. Nuxeo itself (private image,
# Studio registration, build) is done by `finish-nuxeo`.
echo "${LOG_PREFIX} Start MongoDB, OpenSearch and Dashboards" | tee -a ${INSTALL_LOG}
docker compose --project-directory ${COMPOSE_DIR} --ansi never pull mongo opensearch dashboards 2>&1 | tee -a ${INSTALL_LOG}
docker compose --project-directory ${COMPOSE_DIR} --ansi never up --detach --no-color mongo opensearch dashboards 2>&1 | tee -a ${INSTALL_LOG}

# Fix up permissions (after the docker commands, so `docker login` works later
# for the ubuntu user)
mkdir -p ${HOME}/.docker
chown -R nuxeo:ubuntu ${TMP_DIR}
chown -R ubuntu:ubuntu ${COMPOSE_DIR} ${HOME}/.docker

echo "${LOG_PREFIX} Configure Nuxeo => DONE" | tee -a ${INSTALL_LOG}

echo "${LOG_PREFIX} Install Misc." | tee -a ${INSTALL_LOG}
# Update some defaults
update-alternatives --set editor /usr/bin/vim.basic
echo "${LOG_PREFIX} Install Misc. => DONE" | tee -a ${INSTALL_LOG}

# Configure reverse-proxy
cat << EOF > /etc/apache2/sites-available/nuxeo.conf
<VirtualHost _default_:80>
    ServerName  ${FQDN}
    CustomLog /var/log/apache2/nuxeo_access.log combined
    ErrorLog /var/log/apache2/nuxeo_error.log
    Redirect permanent / https://${FQDN}/
</VirtualHost>

<VirtualHost _default_:443 >

    ServerName  ${FQDN}

    CustomLog /var/log/apache2/nuxeo_access.log combined
    ErrorLog /var/log/apache2/nuxeo_error.log

    DocumentRoot /var/www

    ProxyRequests   Off
     <Proxy * >
        Order allow,deny
        Allow from all
     </Proxy>

    <Location /dashboards>
      AuthUserFile /etc/apache2/passwords
      AuthName authorization
      AuthType Basic
      require valid-user
    </Location>

    RewriteEngine   On
    RewriteRule ^/$ /nuxeo/ [R,L]
    RewriteRule ^/nuxeo$ /nuxeo/ [R,L]
    RewriteRule ^/dashboards$ /dashboards/ [R,L]

    ProxyPass           /nuxeo/         http://localhost:8080/nuxeo/
    ProxyPass           /ARender/       http://localhost:8080/ARender/
    ProxyPass           /dashboards/        http://localhost:5601/dashboards/
    ProxyPassReverse    /nuxeo/         http://localhost:8080/nuxeo/
    ProxyPassReverse    /ARender/       http://localhost:8080/ARender/
    ProxyPassReverse    /dashboards/        http://localhost:5601/dashboards/
    ProxyPreserveHost   On

    # WSS
    ProxyPass         /_vti_bin/     http://localhost:8080/_vti_bin/
    ProxyPass         /_vti_inf.html http://localhost:8080/_vti_inf.html
    ProxyPassReverse  /_vti_bin/     http://localhost:8080/_vti_bin/
    ProxyPassReverse  /_vti_inf.html http://localhost:8080/_vti_inf.html

    RequestHeader   append nuxeo-virtual-host "https://${FQDN}/"

    # Retain TLS1.1 for backwards compatibility until Jan 2020
    # These must be *after* the Certbot entry
    #XXX SSLProtocol all -SSLv2 -SSLv3 -TLSv1
    # SSLProtocol all -SSLv2 -SSLv3 -TLSv1 -TLSv1.1
    # Enable high ciphers for 3rd party security scanners
    #XXX SSLCipherSuite HIGH:!aNULL:!MD5:!3DES

    ## BEGIN SUPINT-655 ##
    <Location "/nuxeo/incl">
      RewriteRule .* - [R=404,L,NC]
    </Location>
    ## END SUPINT-655 ##

    Header edit Set-Cookie ^(.*)$ \$1;SameSite=None;Secure

</VirtualHost>
EOF

# Add gzip compression for the REST API
cat > /etc/apache2/mods-available/deflate.conf <<EOF
<IfModule mod_deflate.c>
        <IfModule mod_filter.c>
                # these are known to be safe with MSIE 6
                AddOutputFilterByType DEFLATE text/html text/plain text/xml

                # everything else may cause problems with MSIE 6
                AddOutputFilterByType DEFLATE text/css
                AddOutputFilterByType DEFLATE application/x-javascript application/javascript application/ecmascript
                AddOutputFilterByType DEFLATE application/rss+xml
                AddOutputFilterByType DEFLATE application/xml
                AddOutputFilterByType DEFLATE application/json
        </IfModule>
</IfModule>
EOF

a2enmod proxy proxy_http rewrite ssl headers
a2dissite 000-default
a2ensite nuxeo

# Basic auth for /dashboards: random password, unique to this instance
DASHBOARDS_PASS=$(openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 20)
printf '%s\n' "${DASHBOARDS_PASS}" | htpasswd -i -c /etc/apache2/passwords kibana
(
  umask 077
  printf 'URL:      https://%s/dashboards/\nUser:     kibana\nPassword: %s\n' "${FQDN}" "${DASHBOARDS_PASS}" > /home/ubuntu/dashboards-password
)
chown ubuntu:ubuntu /home/ubuntu/dashboards-password
unset DASHBOARDS_PASS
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
if [ ! -f /home/ubuntu/.finish-nuxeo-done ]; then
  echo "Nuxeo is not set up yet: run finish-nuxeo"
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
alias mytail='nxl'
alias vilog='stack vilog'
alias mydu='du -sh */'

# Add stack management and QOL aliases
source ${COMPOSE_DIR}/aliases.sh

# Override some of the above for cloud usage
alias stack='make -e -f ${COMPOSE_DIR}/Makefile'

# Extras for cloud usage
alias nxenv='vim ${COMPOSE_DIR}/.env'
alias nxconf='vim ${CONF_DIR}/system.conf'

figlet $FQDN
nx-setup-status
EOF

# Set up vim for ubuntu user
cat << EOF > /home/ubuntu/.vimrc
" Set the filetype based on the file's extension, but only if
" 'filetype' has not already been set
au BufRead,BufNewFile *.conf setfiletype conf
EOF
echo "${LOG_PREFIX} Setup profile, ubuntu, etc. => DONE" | tee -a ${INSTALL_LOG}

echo "${LOG_PREFIX} Complete" | tee -a ${INSTALL_LOG}
