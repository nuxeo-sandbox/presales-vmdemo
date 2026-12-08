# Description

Tooling to automate the creation of a Nuxeo demo instance on GCP via [Terraform](https://developer.hashicorp.com/terraform).

# Installation

Install [Terraform CLI](https://developer.hashicorp.com/terraform/tutorials/gcp-get-started/install-cli).

For Hyland team members, use these commands to set/refresh the GCP credentials on your computer:

```bash
gcloud auth login                     # Credentials for gcloud CLI commands
gcloud auth application-default login # Credentials for Terraform
```

Install tooling:

```bash
git clone https://github.com/nuxeo-sandbox/presales-vmdemo
cd presales-vmdemo/gcp/terraform
```

# Create Resources

You can use the bootstrap script to automate resource creation, or handle it manually using the Terraform CLI. Note that in either case we use [Workspaces](https://developer.hashicorp.com/terraform/language/state/workspaces) to separate our instances.

## Bootstrap Script

Use the included script to automate the setup:

```bash
./create-nuxeo-gcp.sh
```

The script will prompt for all needed values, but you may also supply param values via environment vars, e.g.:

```bash
NX_STACK_NAME=my-stack NX_STUDIO_PROJECT=my-studio-project NX_USE_NEV=false NX_DNS_NAME=my-dns-name NX_NEV_VERSION=2025.2.0 ./create-nuxeo-gcp.sh
```

Available variables:

Var | Purpose | Default
--- | --- | ---
`NX_STACK_NAME` | Used for Compute Instance ID | n/a
`NX_STUDIO_PROJECT` | Nuxeo Studio Project ID | n/a
`NX_CUSTOMER` | Prospect company name or 'generic' | n/a
`NX_ZONE` | Deployment zone | `us-central1-a`
`NX_NUXEO_VERSION` | Nuxeo Docker image version | `2025`
`NX_MACHINE_TYPE` | Compute Engine instance type | `e2-standard-2`
`NX_DISK_SIZE` | Boot disk size (in GB) for the Nuxeo instance | `50`
`NX_AUTO_START` | Start Nuxeo stack after instance creation | `true`
`NX_DNS_NAME` | URL i.e. `NX_DNS_NAME.gcp.cloud.nuxeo.com` | `$NX_STACK_NAME`
`NX_NPD_BRANCH` | Branch of `nuxeo-presales-docker` to use | `master`
`NX_USE_NEV` | Deploy NEV? | `false`
`NX_NEV_VERSION` | Version of NEV to deploy | `2026.4.0`
`NX_NEV_DISK_SIZE` | Boot disk size (in GB) for the NEV instance | `40`
`NX_KEEP_ALIVE` | Control auto shutdown | `20h00m`

Don't forget to make the script executable if needed:

```bash
chmod u+x create-nuxeo-gcp.sh
```

## Terraform CLI

Deploy using Terraform CLI directly:

```bash
terraform workspace new <stack_name>
terraform apply <params>
```

Possible params are:

Param | Purpose | Default
--- | --- | ---
stack_name | Used for Compute Instance ID | n/a
dns_name | URL e.g. "dns_name.gcp.cloud.nuxeo.com" | stack_name
nuxeo_version | Nuxeo Docker image version |
nx_studio | Nuxeo Studio Project ID | n/a
nuxeo_zone | Deployment zone | us-central1-a
machine_type | Compute Engine instance type | e2-standard-2
disk_size | Boot disk size (in GB) for the Nuxeo instance | 50
auto_start | Start Nuxeo stack after instance creation | true
with_nev | Deploy NEV? | false
nev_version | Version of NEV to deploy | 2026.4.0
nev_disk_size | Boot disk size (in GB) for the NEV instance | 40
nuxeo_keep_alive | Control auto shutdown | 20h00m
customer | Prospect company name or 'generic' | n/a
npd_branch | Branch of `nuxeo-presales-docker` to use | `master`

NB: params are not required. Terraform will prompt you to enter values as needed, but if you want to override any default values you must pass the new value, Terraform won't prompt for values that have a default.

Example:

```bash
terraform apply -var="stack_name=my-stack-name" -var="nx_studio=my-studio-project" -var="with_nev=false"
```

# Destroy Resources

Make sure to select the correct Workspace for the resources that you want to destroy. You can run `terraform workspace list` to find the Workspace name.

```bash
terraform workspace select <stack_name>
```

## Script

Use the included script to automate the deletion:

```bash
./destroy-nuxeo-gcp.sh
```

Don't forget to make the script executable if needed:

```bash
chmod u+x destroy-nuxeo-gcp.sh
```

## Terraform CLI

You can do it manually as well. You *must* specify the stack name when running `terraform apply --destroy`. You can parameterize it like so:

```bash
terraform apply --destroy -var="stack_name=my-stack-name"
```

Note: `terraform apply --destroy` will prompt for any variable values that don't have a default. Other than the stack name, you can just press enter or, if the value can't be null, you can enter junk. Cf. https://github.com/hashicorp/terraform/issues/23552 and https://github.com/hashicorp/terraform/pull/29291

Delete the stack's binaries from the shared bucket:

```bash
gcloud storage rm --recursive gs://nuxeo-demo-shared-bucket-us/<stack_name>/
```

If you're done with this project, delete the Workspace:

```bash
terraform workspace select default # You have to switch to a different Workspace before you delete
terraform workspace delete <stack_name>
```

# About Hyland Nuxeo

Hyland Nuxeo is an open source Content Services platform, written in Java. Data can be stored in both SQL & NoSQL databases. The development of the Nuxeo Platform is mostly done by Hyland employees with an open development model. The source code, documentation, roadmap, issue tracker, testing, benchmarks are all public.

Organizations across industries such as financial services, insurance, manufacturing, healthcare, and government use Nuxeo to build a wide range of information management solutions on a single platform. Its schema-flexible metadata and content models let the same platform be adapted to different industries and their requirements.

More information is available at [https://www.hyland.com/products/nuxeo-platform](https://www.hyland.com/products/nuxeo-platform).

# About Hyland

[Hyland](https://www.hyland.com) is a leading content services provider that enables thousands of organizations to deliver better experiences to the people they serve. Learn more at [hyland.com](https://www.hyland.com).


