# Description

Provisioning scripts for the demo EC2 instances. The `setup-*` scripts run automatically on first boot and configure the host from the environment variables the template passes in. They do not use any shared credential: the `finish-*` scripts, run by hand on the instance, ask for them. `newDNS.sh` is a maintenance script run by hand.

# Scripts

- `setup-nuxeo.sh` - Runs on first boot of a Nuxeo instance. Sets the hostname/FQDN, applies required kernel settings, clones the [nuxeo-presales-docker](https://github.com/nuxeo-sandbox/nuxeo-presales-docker) compose stack, writes its `.env` and conf files (credentials are left as `CHANGE_ME`), configures Apache and starts MongoDB, OpenSearch and OpenSearch Dashboards. It does not build nor start Nuxeo, and does not create the TLS certificate. The `/dashboards` password is random and saved in `/home/ubuntu/dashboards-password`. Progress is logged to `/var/log/nuxeo_install.log`.
- `setup-nev.sh` - Equivalent for a NEV instance. Clones the [nuxeo-presales-nev](https://github.com/nuxeo-sandbox/nuxeo-presales-nev) compose stack, writes its `.env` and configures Apache. It does not pull nor start NEV. Progress is logged to `/var/log/nev_install.log`.
- `finish-nuxeo.sh` - Installed as `/usr/local/bin/finish-nuxeo`. Run it as `ubuntu` once the install is complete: it asks for the Studio project/user/token, a `docker-private.packages.nuxeo.com` user token, the WorkMail password and the Content Intelligence client ID/secret (secret values are not displayed), writes them, logs in to the registry, registers the instance (CLID), builds the image (with `security-mitigate-nxeng-1102`), starts Nuxeo and checks the package is started. It then offers to remove the Studio token and the registry login. It can be run again; Enter keeps the current values.
- `finish-nev.sh` - Installed as `/usr/local/bin/finish-nev`. Same for NEV: asks for a `docker-arender.packages.nuxeo.com` user token, pulls and starts NEV, then offers to log out.
- `newDNS.sh` - Run by hand (as root) on an existing instance to move it to a new DNS name after you change its `dnsName` tag. It rewrites the FQDN across the host config (env file, Apache vhost, compose `.env`) and optionally removes the old certificate. The new certificate is then created from your computer with `nxpcert.sh <new-dns-name>` (see [ec2-instance-connect-tools](../ec2-instance-connect-tools/README.md)). See the header comment in the script for the full procedure. Note: This is automatically installed on the instance.

The scripts installed on the instance (`finish-*`, `newDNS.sh`) are downloaded from the same branch as the `setup-*` script (`GitBranch` / `NEVGitBranch` parameters of the template).

# About Hyland Nuxeo

Hyland Nuxeo is an open source Content Services platform, written in Java. Data can be stored in both SQL & NoSQL databases. The development of the Nuxeo Platform is mostly done by Hyland employees with an open development model. The source code, documentation, roadmap, issue tracker, testing, benchmarks are all public.

Organizations across industries such as financial services, insurance, manufacturing, healthcare, and government use Nuxeo to build a wide range of information management solutions on a single platform. Its schema-flexible metadata and content models let the same platform be adapted to different industries and their requirements.

More information is available at [https://www.hyland.com/products/nuxeo-platform](https://www.hyland.com/products/nuxeo-platform).

# About Hyland

[Hyland](https://www.hyland.com) is a leading content services provider that enables thousands of organizations to deliver better experiences to the people they serve. Learn more at [hyland.com](https://www.hyland.com).
