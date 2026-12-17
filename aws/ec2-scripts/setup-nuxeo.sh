#!/bin/bash

# Installation can take time.
# You can tail -F /var/log/nuxeo_install.log to see basic install progress
# You can tail -F /var/log/syslog to see the full startup and check for errors

# Environment variables are passed via the CloudFormation template at
# Resources.NuxeoInstance.Properties.UserData["Fn::Base64"]["Fn::Sub"]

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

# Secrets for instance
MAIL_PASS=$(aws secretsmanager get-secret-value --secret-id workmail_default_password --region us-west-2 | jq -r '.SecretString|fromjson|.workmail_default_password')

# Content Intelligence credentials for presales-nxai
CIC_CLIENT_ID=$(aws secretsmanager get-secret-value --secret-id cic_presales_credential --region us-west-2 | jq -r '.SecretString|fromjson|.cic_client_id')
CIC_CLIENT_SECRET=$(aws secretsmanager get-secret-value --secret-id cic_presales_credential --region us-west-2 | jq -r '.SecretString|fromjson|.cic_client_secret')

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
mail.transport.password=${MAIL_PASS}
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
nuxeo.hyland.cic.enrichment.clientId=${CIC_CLIENT_ID}
nuxeo.hyland.cic.enrichment.clientSecret=${CIC_CLIENT_SECRET}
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


# Register the nuxeo instance
echo "$(date) Configure Studio Project [${NX_STUDIO}]" | tee -a ${INSTALL_LOG}

# Home required by 'docker'
export HOME="/home/ubuntu"

# Get credentials for Studio & Repository
aws secretsmanager get-secret-value --secret-id connect_shared_presales_credential --region us-west-2 > /root/creds.json

# Log in to docker
DOCKER_USER=$(jq -r '.SecretString|fromjson|.docker_presales_user' < /root/creds.json)
DOCKER_PASS=$(jq -r '.SecretString|fromjson|.docker_presales_pwd' < /root/creds.json)
echo ${DOCKER_PASS} | docker login -u ${DOCKER_USER} --password-stdin docker-private.packages.nuxeo.com 2>&1 | tee -a ${INSTALL_LOG}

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
# Make sure to install S3 plugin if needed
if [[ "${S3BUCKET}" == "Create" || "${S3BUCKET}" == "Shared" ]]; then
  AUTO_PACKAGES="${AUTO_PACKAGES} amazon-s3-online-storage"
fi

# In AWS we default to baking the packages into the image
ENV_BUILD_PACKAGES="${STUDIO_PACKAGE} ${AUTO_PACKAGES} ${ARENDER_ADDON} ${NUXEO_PACKAGES}"
ENV_NUXEO_PACKAGES="${STUDIO_PACKAGE}"

# Retreive stored password for `nuxeo_presales`
CREDENTIALS=$(jq -r '.SecretString|fromjson|.connect_presales_pwd' < /root/creds.json)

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
STUDIO_CREDENTIALS=${CREDENTIALS}
EOF

# Make env not as hidden
ln -s ${NUXEO_ENV} ${COMPOSE_DIR}/env

DOCKERFILE="build_nuxeo/Dockerfile"

# Add newDNS script
curl https://raw.githubusercontent.com/nuxeo-sandbox/presales-vmdemo/master/aws/ec2-scripts/newDNS.sh > ${TMP_DIR}/newDNS.sh
chmod +x ${TMP_DIR}/newDNS.sh
mv ${TMP_DIR}/newDNS.sh /usr/local/sbin/newDNS.sh

# Fix up permissions
rm -f /root/creds.json
chown -R nuxeo:ubuntu ${TMP_DIR}
chown -R ubuntu:ubuntu ${COMPOSE_DIR} ${HOME}/.docker

# Make the `init` folder writable by the container user so it can copy the
# server's default log4j2.xml out to the host.
chmod 777 ${COMPOSE_DIR}/init

# Use the source image to register the project
docker pull --quiet ${NUXEO_IMAGE} 2>&1 | tee -a ${INSTALL_LOG}

# Auto-start if Studio project defined
if [ -n "${NX_STUDIO}" ]; then
  echo "Registering Nuxeo..." | tee -a ${INSTALL_LOG}
  sh -c "cd ${COMPOSE_DIR} && ./generate_clid.sh"

  # Build / Pull images
  echo "Pulling other images..." | tee -a ${INSTALL_LOG}
  docker compose --project-directory ${COMPOSE_DIR} --ansi never pull --ignore-buildable | tee -a ${INSTALL_LOG}

  if [[ "${AUTO_START}" == "true" ]]; then
    echo "Building images..." | tee -a ${INSTALL_LOG}
    docker compose --project-directory ${COMPOSE_DIR} --ansi never build --progress plain 2>&1 | tee -a ${INSTALL_LOG}

    echo "Starting Nuxeo stack" | tee -a ${INSTALL_LOG}
    docker compose --project-directory ${COMPOSE_DIR} --ansi never up --detach --no-color 2>&1 | tee -a ${INSTALL_LOG}
  fi

  # Fix up permissions
  chown -R ubuntu:ubuntu ${HOME}/.docker

fi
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

    # Requests sent from Apache to Tomcat are http. So Nuxeo CSRF protection
    # would fail since the Origin would not match.

    # This tells Nuxeo CSRF protection Nuxeo's public URL (which is https always
    # in our demos) so it can perform an accurate comparison.
    RequestHeader   append nuxeo-virtual-host "https://${FQDN}/"

    # CORS check can't use nuxeo-virtual-host, we need X-Forwarded-Proto.
    # Without this, the CORS filter sees http and treats same-origin requests as
    # cross-origin when they differ only by protocol.
    RequestHeader   set X-Forwarded-Proto "https"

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

KIBANA_PASS=$(aws secretsmanager get-secret-value --secret-id kibana_default_password --region us-west-2 | jq -r '.SecretString|fromjson|.kibana_default_password')
htpasswd -b -c /etc/apache2/passwords kibana "${KIBANA_PASS}"
apache2ctl -k graceful

# Restart apache
echo "Restarting Apache"
systemctl restart apache2

# Enable SSL certs
echo "${LOG_PREFIX} Enable Certbot Certificate" | tee -a ${INSTALL_LOG}
certbot -q --apache --redirect --hsts --uir --agree-tos -m wwpresalesdemos@hyland.com -d ${FQDN} | tee -a ${INSTALL_LOG}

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
EOF

# Set up vim for ubuntu user
cat << EOF > /home/ubuntu/.vimrc
" Set the filetype based on the file's extension, but only if
" 'filetype' has not already been set
au BufRead,BufNewFile *.conf setfiletype conf
EOF
echo "${LOG_PREFIX} Setup profile, ubuntu, etc. => DONE" | tee -a ${INSTALL_LOG}

echo "${LOG_PREFIX} Complete" | tee -a ${INSTALL_LOG}
