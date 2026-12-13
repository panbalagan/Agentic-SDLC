#!/usr/bin/env bash
# One-time setup for the Azure Sandbox workflow (.github/workflows/azure-sandbox.yml).
#
# Creates, in the given subscription:
#   - the resource provider registrations the stack needs
#   - a storage account and container for Terraform state (Entra ID auth, no shared keys)
#   - an Entra ID app that GitHub Actions signs in as, trusted through OpenID Connect for the
#     repository's `azure-sandbox` environment only (no client secret anywhere)
#   - Owner on the subscription for that app (Terraform creates role assignments), and
#     Storage Blob Data Contributor on the state account
# and then sets, or prints, the GitHub repository variables the workflow reads.
#
# Run it with the Azure CLI, signed in as someone who can create app registrations and assign
# Owner on the subscription. Re-running it is safe: existing pieces are reused.
#
# Usage: terraform-azure/bootstrap/sandbox-setup.sh <subscription-id> <location> [owner/repo]
#   e.g. terraform-azure/bootstrap/sandbox-setup.sh 00000000-0000-0000-0000-000000000000 swedencentral panbalagan/Agentic-SDLC

set -euo pipefail

if [ "$#" -lt 2 ]; then
  sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
  exit 64
fi

SUBSCRIPTION_ID="$1"
LOCATION="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]' | tr -d ' ')"
REPO="${3:-panbalagan/Agentic-SDLC}"
GITHUB_ENVIRONMENT="azure-sandbox"
STATE_RESOURCE_GROUP="rg-aidlc-tfstate"
APP_NAME="aidlc-sandbox-github"

command -v az >/dev/null || { echo "The Azure CLI (az) is required." >&2; exit 1; }

az account set --subscription "$SUBSCRIPTION_ID"
TENANT_ID="$(az account show --query tenantId -o tsv)"
echo "Subscription $SUBSCRIPTION_ID in tenant $TENANT_ID, region $LOCATION, repository $REPO"

# ── Region check ──
# The stack needs Container Apps dynamic sessions and Flex Consumption function apps.
normalize() { tr '[:upper:]' '[:lower:]' | tr -d ' '; }
if ! az provider show -n Microsoft.App \
  --query "resourceTypes[?resourceType=='sessionPools'].locations[]" -o tsv 2>/dev/null |
  normalize | grep -qx "$LOCATION"; then
  echo "WARNING: $LOCATION is not listed for Container Apps session pools; the agent runtime will fail there." >&2
fi
if az functionapp list-flexconsumption-locations -o tsv --query "[].name" >/dev/null 2>&1 &&
  ! az functionapp list-flexconsumption-locations -o tsv --query "[].name" | normalize | grep -qx "$LOCATION"; then
  echo "WARNING: $LOCATION is not listed for Flex Consumption function apps." >&2
fi

# ── Resource providers ──
echo "Registering resource providers"
for namespace in Microsoft.App Microsoft.Cdn Microsoft.ContainerRegistry Microsoft.DocumentDB \
  Microsoft.DurableTask Microsoft.Insights Microsoft.KeyVault Microsoft.ManagedIdentity \
  Microsoft.Network Microsoft.OperationalInsights Microsoft.SignalRService Microsoft.Storage \
  Microsoft.Web; do
  az provider register --namespace "$namespace" --output none
done

# ── Terraform state ──
# A name derived from the subscription keeps re-runs idempotent and stays within 24 characters.
sha256() { if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi; }
STATE_STORAGE_ACCOUNT="aidlctf$(printf '%s' "$SUBSCRIPTION_ID" | sha256 | cut -c1-12)"
echo "Terraform state: $STATE_RESOURCE_GROUP / $STATE_STORAGE_ACCOUNT / tfstate"
az group create --name "$STATE_RESOURCE_GROUP" --location "$LOCATION" --output none
if ! az storage account show --name "$STATE_STORAGE_ACCOUNT" --resource-group "$STATE_RESOURCE_GROUP" --output none 2>/dev/null; then
  az storage account create \
    --name "$STATE_STORAGE_ACCOUNT" \
    --resource-group "$STATE_RESOURCE_GROUP" \
    --location "$LOCATION" \
    --sku Standard_LRS \
    --kind StorageV2 \
    --min-tls-version TLS1_2 \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    --output none
fi
az storage account blob-service-properties update \
  --account-name "$STATE_STORAGE_ACCOUNT" \
  --resource-group "$STATE_RESOURCE_GROUP" \
  --enable-versioning true \
  --output none
# Through Azure Resource Manager, so no data-plane role is needed to create it.
az storage container-rm create \
  --storage-account "$STATE_STORAGE_ACCOUNT" \
  --resource-group "$STATE_RESOURCE_GROUP" \
  --name tfstate \
  --output none
STATE_ACCOUNT_ID="$(az storage account show --name "$STATE_STORAGE_ACCOUNT" --resource-group "$STATE_RESOURCE_GROUP" --query id -o tsv)"

# ── GitHub Actions identity ──
CLIENT_ID="$(az ad app list --display-name "$APP_NAME" --query '[0].appId' -o tsv)"
if [ -z "$CLIENT_ID" ]; then
  echo "Creating app registration $APP_NAME"
  CLIENT_ID="$(az ad app create --display-name "$APP_NAME" --sign-in-audience AzureADMyOrg --query appId -o tsv)"
fi
PRINCIPAL_ID="$(az ad sp show --id "$CLIENT_ID" --query id -o tsv 2>/dev/null || true)"
if [ -z "$PRINCIPAL_ID" ]; then
  PRINCIPAL_ID="$(az ad sp create --id "$CLIENT_ID" --query id -o tsv)"
fi

# Tokens are trusted only for jobs that run in the repository's azure-sandbox environment.
SUBJECT="repo:${REPO}:environment:${GITHUB_ENVIRONMENT}"
if [ "$(az ad app federated-credential list --id "$CLIENT_ID" --query "length([?subject=='${SUBJECT}'])" -o tsv)" = "0" ]; then
  echo "Adding federated credential for $SUBJECT"
  az ad app federated-credential create --id "$CLIENT_ID" --output none --parameters "{
    \"name\": \"github-${GITHUB_ENVIRONMENT}\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"${SUBJECT}\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }"
fi

assign() { # role scope
  if [ "$(az role assignment list --assignee "$PRINCIPAL_ID" --role "$1" --scope "$2" --query 'length(@)' -o tsv)" = "0" ]; then
    az role assignment create --assignee-object-id "$PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
      --role "$1" --scope "$2" --output none
  fi
}
echo "Granting Owner on the subscription and state access to $APP_NAME"
assign Owner "/subscriptions/${SUBSCRIPTION_ID}"
assign "Storage Blob Data Contributor" "$STATE_ACCOUNT_ID"

# ── GitHub repository variables ──
# Identifiers only; none of these is a secret. (Plain lines, not an associative array, so the
# script also runs on the bash 3.2 that macOS ships.)
VARIABLES="AZURE_CLIENT_ID=$CLIENT_ID
AZURE_TENANT_ID=$TENANT_ID
AZURE_SUBSCRIPTION_ID=$SUBSCRIPTION_ID
AZURE_LOCATION=$LOCATION
AZURE_STATE_RESOURCE_GROUP=$STATE_RESOURCE_GROUP
AZURE_STATE_STORAGE_ACCOUNT=$STATE_STORAGE_ACCOUNT"

if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  echo "Setting repository variables on $REPO"
  while IFS='=' read -r name value; do
    gh variable set "$name" --repo "$REPO" --body "$value"
  done <<<"$VARIABLES"
else
  echo
  echo "Add these repository variables in GitHub: Settings > Secrets and variables > Actions > Variables"
  while IFS='=' read -r name value; do
    printf '  %-28s %s\n' "$name" "$value"
  done <<<"$VARIABLES"
fi

echo
echo "Done. Run the 'Azure Sandbox' workflow from the Actions tab, starting with action 'plan'."
