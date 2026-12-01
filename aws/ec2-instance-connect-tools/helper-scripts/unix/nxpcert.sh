#!/bin/bash
#
# nxpcert.sh - Get or renew the Let's Encrypt certificate of a demo instance
# whose ports 80/443 are closed.
#
# Let's Encrypt checks the domain over HTTP (port 80), from addresses that are
# not published. This script, run from your computer:
#   1. finds the instance and its security group,
#   2. waits until <dnsName>.cloud.nuxeo.com points to the instance,
#   3. opens TCP 80 to 0.0.0.0/0 (rule described "TEMP certbot ..."),
#   4. runs certbot on the instance (through EC2 Instance Connect, like nxpssh.sh),
#   5. removes the rule it added, in all cases (success, error, Ctrl-C).
#
# Requirements: AWS CLI v2 with an authenticated session allowed to change the
# security group, and the SSH config from ../../ssh-config (same as nxpssh.sh).

scriptName=$(basename "$0")

function usage {
  echo
  echo "Usage: $scriptName [-p profile] [-r region] [-u user] [-g sg-id] [-f] [-n] <instance_identifier>"
  echo
  echo "Arguments:"
  echo "  instance_identifier   The EC2 instance; can be ID, Name, dnsName, or host."
  echo
  echo "Options:"
  echo "  -p string   AWS CLI profile to use; default is the current one (AWS_PROFILE or 'default')."
  echo "  -r string   AWS region. If not specified, will use \$AWS_REGION, region of selected profile, or 'us-east-1' (in that order)."
  echo "  -u user     The user for the host OS; default is 'ubuntu'"
  echo "  -g sg-id    Security group to open, when the instance has several."
  echo "  -f          Force the renewal of an existing certificate (by default, certbot renews only when"
  echo "              it expires in less than 30 days)."
  echo "  -n          Dry run: find the instance and check the DNS, change nothing."
  echo
  echo "Examples:"
  echo "  $scriptName my-demo                   Certificate for my-demo.cloud.nuxeo.com."
  echo "  $scriptName my-demo-nev               Certificate of the NEV instance of my-demo."
  echo "  $scriptName -r eu-west-1 my-demo      Same, in region eu-west-1."
  echo "  $scriptName -f my-demo                Force the renewal."
}

profile=""
region=""
user=""
instance_identifier=""
instance_id=""
sg_id=""
force=""
dry_run=""

DEFAULT_REGION="us-east-1"
DEFAULT_USER="ubuntu"
DOMAIN="cloud.nuxeo.com"
CERTBOT_EMAIL="wwpresalesdemos@hyland.com"
DNS_WAIT_SECONDS=300

export AWS_PAGER=""

#===============================================================================
# Handle options.
#===============================================================================
while getopts ":r:p:u:g:fnh" opt;
do
  case ${opt} in
    r) region=$OPTARG ;;
    p) profile=$OPTARG ;;
    u) user=$OPTARG ;;
    g) sg_id=$OPTARG ;;
    f) force="true" ;;
    n) dry_run="true" ;;
    h) usage; exit 0 ;;
    \?) usage; exit 1 ;;
    :)
      echo "Option -$OPTARG requires an argument." >&2
      exit 1
      ;;
  esac
done
shift $((OPTIND - 1))

instance_identifier=$1
if [ -z "$instance_identifier" ]
then
  usage
  echo
  echo -e "$scriptName: error: the following arguments are required: instance_identifier"
  echo
  exit 2
fi

# Cleanup if needed (remove cloud.nuxeo.com)
instance_identifier=${instance_identifier%.${DOMAIN}}

# The profile is exported so that the SSH proxy (aws-proxy.sh) uses it too
if [ -n "$profile" ]
then
  export AWS_PROFILE=$profile
fi

if [ -z "$region" ]; then region=$AWS_REGION; fi
if [ -z "$region" ]; then region=$(aws configure get region 2>/dev/null); fi
if [ -z "$region" ]; then region=$DEFAULT_REGION; fi
export AWS_REGION=$region

if [ -z "$user" ]; then user=$DEFAULT_USER; fi

fail() {
  echo >&2
  echo "$scriptName: error: $*" >&2
  echo >&2
  exit 3
}

#===============================================================================
# Find the instance.
#===============================================================================
find_instance() {
  aws ec2 describe-instances --region "$region" \
    --filters Name=instance-state-name,Values=running "$@" \
    --query 'Reservations[].Instances[].[InstanceId]' --output text
}

if [[ $instance_identifier == "i-"* ]]; then
  instance_id=$instance_identifier
fi
if [ -z "$instance_id" ]; then
  instance_id=$(find_instance "Name=tag:dnsName,Values=${instance_identifier}")
fi
if [ -z "$instance_id" ]; then
  instance_id=$(find_instance "Name=tag:Name,Values=${instance_identifier}")
fi
if [[ ${instance_id} == *[[:space:]]* ]]; then
  fail "found more than one running instance for \"${instance_identifier}\"; use its instance ID"
fi
[ -n "$instance_id" ] || fail "no running instance found for \"$instance_identifier\" in $region"

read -r public_ip dns_name < <(aws ec2 describe-instances --region "$region" --instance-ids "$instance_id" \
  --query 'Reservations[0].Instances[0].[PublicIpAddress, Tags[?Key==`dnsName`].Value | [0]]' --output text)
instance_sgs=$(aws ec2 describe-instances --region "$region" --instance-ids "$instance_id" \
  --query 'Reservations[0].Instances[0].SecurityGroups[].GroupId' --output text)

[ -n "$public_ip" ] && [ "$public_ip" != "None" ] || fail "instance $instance_id has no public IP"
[ -n "$dns_name" ] && [ "$dns_name" != "None" ] || fail "instance $instance_id has no 'dnsName' tag"
fqdn="${dns_name}.${DOMAIN}"

if [ -n "$sg_id" ]; then
  [[ " $instance_sgs " == *" $sg_id "* ]] || fail "$sg_id is not a security group of $instance_id ($instance_sgs)"
elif [[ $instance_sgs == *[[:space:]]* ]]; then
  fail "instance $instance_id has several security groups ($instance_sgs); choose one with -g"
else
  sg_id=$instance_sgs
fi

echo
echo "Region:         $region"
echo "Instance ID:    $instance_id"
echo "FQDN:           $fqdn"
echo "Public IP:      $public_ip"
echo "Security group: $sg_id"

#===============================================================================
# Wait until the public DNS points to the instance (Let's Encrypt resolves it).
#===============================================================================
resolve() {
  if command -v dig > /dev/null 2>&1; then
    dig +short "$fqdn" A @8.8.8.8 2>/dev/null
  else
    python3 -c 'import socket,sys; print("\n".join(socket.gethostbyname_ex(sys.argv[1])[2]))' "$fqdn" 2>/dev/null
  fi
}

echo
echo "Checking that $fqdn points to $public_ip..."
waited=0
until resolve | grep -qx "$public_ip"
do
  if [ "$waited" -ge "$DNS_WAIT_SECONDS" ]; then
    fail "$fqdn does not resolve to $public_ip after $((DNS_WAIT_SECONDS / 60)) minutes (got: $(resolve | tr '\n' ' ')). Nothing was changed."
  fi
  printf '.'
  sleep 10
  waited=$((waited + 10))
done
echo "OK"

if [ -n "$dry_run" ]; then
  echo
  echo "Dry run: nothing was changed."
  exit 0
fi

#===============================================================================
# Open TCP 80 to the world, and make sure it is closed again on exit.
#===============================================================================
rule_id=""
rule_description="TEMP certbot $(date -u +%Y-%m-%dT%H:%M:%SZ) by nxpcert.sh (pid $$)"
rule_added=""
cleaned=""

close_port_80() {
  [ -n "$cleaned" ] && return
  cleaned="true"
  [ -n "$rule_added" ] || return

  # Interrupted right after the call: find the rule by its unique description
  if [ -z "$rule_id" ] || [ "$rule_id" = "None" ]; then
    rule_id=$(aws ec2 describe-security-group-rules --region "$region" \
      --filters "Name=group-id,Values=$sg_id" \
      --query "SecurityGroupRules[?Description=='$rule_description'].SecurityGroupRuleId" --output text)
  fi
  if [ -z "$rule_id" ] || [ "$rule_id" = "None" ]; then
    echo "No temporary rule found in $sg_id (it was probably not created)."
    return
  fi

  echo
  echo "Closing port 80 (removing rule $rule_id from $sg_id)..."
  aws ec2 revoke-security-group-ingress --region "$region" --group-id "$sg_id" \
    --security-group-rule-ids "$rule_id" > /dev/null
  remaining=$(aws ec2 describe-security-group-rules --region "$region" \
    --filters "Name=group-id,Values=$sg_id" \
    --query "SecurityGroupRules[?SecurityGroupRuleId=='$rule_id'].SecurityGroupRuleId" --output text)
  if [ -n "$remaining" ] && [ "$remaining" != "None" ]; then
    echo
    echo "!!! WARNING: port 80 is STILL OPEN. Remove the rule now:" >&2
    echo "    aws ec2 revoke-security-group-ingress --region $region --group-id $sg_id --security-group-rule-ids $rule_id" >&2
    echo
  else
    echo "Port 80 closed."
  fi
}
trap close_port_80 EXIT
trap 'echo; echo "Interrupted."; exit 130' INT TERM HUP

already_open=$(aws ec2 describe-security-group-rules --region "$region" \
  --filters "Name=group-id,Values=$sg_id" \
  --query "SecurityGroupRules[?IsEgress==\`false\` && CidrIpv4=='0.0.0.0/0' && (IpProtocol=='-1' || (IpProtocol=='tcp' && FromPort<=\`80\` && ToPort>=\`80\`))].[SecurityGroupRuleId, Description]" \
  --output text)

echo
if [ -n "$already_open" ] && [ "$already_open" != "None" ]; then
  # A rule left by an interrupted run of this script is reused, then removed
  leftover=$(printf '%s\n' "$already_open" | awk -F'\t' '$2 ~ /^TEMP certbot / {print $1}')
  others=$(printf '%s\n' "$already_open" | awk -F'\t' '$2 !~ /^TEMP certbot / {print $1}')
  if [ -n "$others" ]; then
    echo "Port 80 is already open to 0.0.0.0/0 in $sg_id ($(echo $others)): the security group is not changed."
  else
    rule_id=$(echo $leftover | awk '{print $1}')
    rule_added="true"
    echo "Reusing the temporary rule $rule_id left by a previous run (it is removed at the end)."
    for extra in $(echo $leftover | cut -d ' ' -f2- -s); do
      aws ec2 revoke-security-group-ingress --region "$region" --group-id "$sg_id" \
        --security-group-rule-ids "$extra" > /dev/null && echo "Removed older temporary rule $extra."
    done
  fi
else
  echo "Opening port 80 to 0.0.0.0/0 in $sg_id (\"$rule_description\")..."
  rule_added="true"
  rule_id=$(aws ec2 authorize-security-group-ingress --region "$region" --group-id "$sg_id" \
    --ip-permissions "[{\"IpProtocol\":\"tcp\",\"FromPort\":80,\"ToPort\":80,\"IpRanges\":[{\"CidrIp\":\"0.0.0.0/0\",\"Description\":\"$rule_description\"}]}]" \
    --query 'SecurityGroupRules[0].SecurityGroupRuleId' --output text) || fail "could not open port 80 in $sg_id"
  echo "Rule $rule_id added."
fi

#===============================================================================
# Run certbot on the instance.
#===============================================================================
if [ -n "$force" ]; then
  renew_options="--force-renewal"
else
  renew_options=""
fi

echo
echo "Running certbot on $instance_id (ssh $user@$instance_id)..."
echo
ssh "$user@$instance_id" "sudo bash -s" << EOF
set -e
if [ -d "/etc/letsencrypt/live/${fqdn}" ]; then
  echo "Existing certificate: renewing it (certbot renews only when it expires in less than 30 days, unless -f)."
  certbot renew --cert-name "${fqdn}" ${renew_options}
else
  echo "No certificate yet: requesting one."
  certbot --apache -n --redirect --hsts --uir --agree-tos --no-eff-email -m "${CERTBOT_EMAIL}" -d "${fqdn}"
fi
echo
certbot certificates --cert-name "${fqdn}" 2>/dev/null | grep -E "Certificate Name|Expiry Date" || true
EOF
certbot_status=$?

# Remove the ephemeral SSH key, as nxpssh.sh does
EPHEMERAL_PRIVATE_SSH_KEY=~/.ssh/aws-proxy.$instance_id.$user
if [[ -e ${EPHEMERAL_PRIVATE_SSH_KEY} ]]; then
  rm "$EPHEMERAL_PRIVATE_SSH_KEY"*
fi

close_port_80

echo
if [ "$certbot_status" -ne 0 ]; then
  echo "$scriptName: certbot failed (exit $certbot_status). See the messages above." >&2
  exit 4
fi
echo "Done: https://$fqdn"
echo "Ports 80/443 stay closed: allow your IP on 443 to use the instance."
