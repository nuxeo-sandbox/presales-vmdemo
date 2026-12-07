#!/bin/bash

# ==============================================================================
# Wrapper script to destroy a Nuxeo stack in GCP using Terraform
# ==============================================================================

# ==============================================================================
# Inputs
# ==============================================================================

# Get the workspace name (it's also the stack name)
nx_stack_name=`terraform workspace show`

if [[ "$nx_stack_name" == "default" ]]; then
    echo "Error: selected workspace should not be 'default'."
    echo "Make sure to select the correct Workspace for the resources that you want to destroy. You can run..."
    echo "    terraform workspace list"
    echo "...to find the Workspace name, then run this to select it:"
    echo "    terraform workspace select <stack_name>"
    exit 1
fi

# These values don't matter, they're not used, but the terraform config requires
# them when they don't have a default value set.
nx_studio_project="foo"
nx_customer="bar"

# ==============================================================================
# Other params
# ==============================================================================

# Reassign just for readability and clarity.
workspace_name=${nx_stack_name}

# Binary store location, must match setup-nuxeo.sh
bucket_url="gs://nuxeo-demo-shared-bucket-us/${nx_stack_name}/"

# params are printed to the screen and passed to Terraform; best to store in an array
params=(
  -var="stack_name=${nx_stack_name}"
  -var="nx_studio=${nx_studio_project}"
  -var="customer=${nx_customer}"
)

# ==============================================================================
# Summarize
# ==============================================================================
echo
echo "Stack name:       ${nx_stack_name}"
echo "Workspace name:   ${workspace_name}"
echo "Binary store:     ${bucket_url}"

echo
echo "Here's what will be executed:"
echo
echo "> terraform apply --destroy ${params[@]}"
echo "> gcloud storage rm --recursive ${bucket_url}"
echo "> terraform workspace select default"
echo "> terraform workspace delete ${workspace_name}"

echo
read -p "Ready? (y|n) [y]: " response
response=${response:-y}
if [[ "$response" != "y" ]]
then
  exit 0
fi

echo

# ==============================================================================
# Do the things
# ==============================================================================
# Only delete binaries if the destroy succeeded and the stack has any.
if terraform apply --destroy ${params[@]} && gcloud storage ls "${bucket_url}" > /dev/null 2>&1
then
  gcloud storage rm --recursive "${bucket_url}"
fi
terraform workspace select default
terraform workspace delete ${workspace_name}
