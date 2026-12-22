#!/usr/bin/env bash

set -e -o pipefail -o nounset

#input variables
ESP_NAMESPACE="${1}"
export ESP_NAMESPACE
GRAFANA_NAMESPACE="${2:-${ESP_NAMESPACE}}"
ESP_PLUGIN_VERSION="${3}"

#optional environment variables - exported for use in other scripts
OAUTH_CLIENT_ID="${OAUTH_CLIENT_ID:-sv_client}"
export OAUTH_CLIENT_ID
OAUTH_CLIENT_SECRET="${OAUTH_CLIENT_SECRET:-secret}"
export OAUTH_CLIENT_SECRET
KEYCLOAK_SUBPATH="${KEYCLOAK_SUBPATH:-auth}"
export KEYCLOAK_SUBPATH

#optional environment variables
OAUTH_TYPE="${OAUTH_TYPE:-viya}"
DRY_RUN="${DRY_RUN:-false}"
INSTALL_GRAFANA="${INSTALL_GRAFANA:-false}"
CONTOUR_PROXY="${CONTOUR_PROXY:-false}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.3.0}"
ENABLE_DATASOURCES="${ENABLE_DATASOURCES:-false}"
ENABLE_NODE_SELECTOR="${ENABLE_NODE_SELECTOR:-false}"

function check_requirements() {
  [ -z "${KUBECONFIG-}" ] && {
    echo "KUBECONFIG environment variable unset." >&2
    exit 1
  }

  [ -z "${ESP_NAMESPACE-}" ] && {
    echo "Usage: ${0} <esp-namespace> <grafana-namespace> <version>" >&2
    exit 1
  }

  [ -z "${ESP_PLUGIN_VERSION-}" ] && {
    echo "Usage: ${0} <esp-namespace> <grafana-namespace> <version>" >&2
    exit 1
  }

  if ! kubectl get namespace "${ESP_NAMESPACE}" 2>/dev/null 1>&2; then
    echo >&2 "ERROR: Namespace ${ESP_NAMESPACE} not found."
    exit 1
  fi

  if ! kubectl get namespace "${GRAFANA_NAMESPACE}" 2>/dev/null 1>&2; then
    echo >&2 "ERROR: Namespace ${GRAFANA_NAMESPACE} not found."
    exit 1
  fi
}

function generate_manifests() {
  if [ -d "./manifests" ]; then
    echo "Existing manifest directory found." >&2
    echo "Removing manifests..."
    rm -r ./manifests/
  fi

  [ -d "./manifests" ] || mkdir "manifests"
  cp -r *.yaml manifests/

  for file in $(find ./manifests/ -name "*.y*ml"); do

    sed -i 's|TEMPLATE_AUTH_URL|'$TEMPLATE_AUTH_URL'|g' $file
    sed -i 's|TEMPLATE_TOKEN_URL|'$TEMPLATE_TOKEN_URL'|g' $file
    sed -i 's|TEMPLATE_API_URL|'$TEMPLATE_API_URL'|g' $file
    sed -i 's|TEMPLATE_SIGNOUT_REDIRECT_URL|'$TEMPLATE_SIGNOUT_REDIRECT_URL'|g' $file

    sed -i 's|TEMPLATE_GRAFANA_DOMAIN|'$GRAFANA_DOMAIN'|g' $file
    sed -i 's|TEMPLATE_ESP_DOMAIN|'$ESP_DOMAIN'|g' $file
    sed -i 's|TEMPLATE_OAUTH_CLIENT_ID|'$OAUTH_CLIENT_ID'|g' $file

    escaped_secret=$(echo "$OAUTH_CLIENT_SECRET" | sed -e 's/[\/&|\\]/\\&/g')
    sed -i "s|TEMPLATE_OAUTH_CLIENT_SECRET|$escaped_secret|g" $file

    if [[ "$GRAFANA_VERSION" =~ ^"11" ]]; then
      sed -i 's|TEMPLATE_ESP_PLUGIN_VAR|'$TEMPLATE_ESP_PLUGIN_VAR_11'|g' $file
      sed -i 's|TEMPLATE_ESP_PLUGIN_SOURCE|'$PLUGIN_STRING_GRAFANA_11'|g' $file
    else
      sed -i 's|TEMPLATE_ESP_PLUGIN_VAR|'$TEMPLATE_ESP_PLUGIN_VAR_12'|g' $file
      sed -i 's|TEMPLATE_ESP_PLUGIN_SOURCE|'$PLUGIN_STRING_GRAFANA_12'|g' $file
    fi

    sed -i 's|TEMPLATE_GRAFANA_VERSION|'$GRAFANA_VERSION'|g' $file

    escaped_scopes=$(echo "$TEMPLATE_OAUTH_SCOPES" | sed -e 's/[\/&|\\]/\\&/g')
    sed -i "s|TEMPLATE_OAUTH_SCOPES|$escaped_scopes|g" "$file"

    if [[ "${DRY_RUN}" == true ]]; then

      if [[ "${INSTALL_GRAFANA}" == false && "${file}" == "./manifests/grafana.yaml" ]]; then
        echo ""
      else
        echo $file
        cat $file
      fi

    fi

  done
}

function patch_datasources() {

  if [[ "${ENABLE_DATASOURCES}" == true ]]; then
    echo "Adding datasources..."
    tmp_file="./manifests/grafana.yaml.tmp"
    kubectl patch -f ./manifests/grafana.yaml --local --patch-file ./manifests/patch-grafana-data-sources.yaml -o yaml > "$tmp_file"
    mv "$tmp_file" ./manifests/grafana.yaml
  fi

}

function patch_nodeselector() {

  if [[ "${ENABLE_NODE_SELECTOR}" == true ]]; then
    echo "Adding node selector..."
    tmp_file="./manifests/grafana.yaml.tmp"
    kubectl patch -f ./manifests/grafana.yaml --local --patch-file ./manifests/patch-grafana-node-selector.yaml -o yaml > "$tmp_file"
    mv "$tmp_file" ./manifests/grafana.yaml
  fi

}

check_requirements

echo "Fetching required deployment information..."

#Work out the domain names
. get-domain-name.sh $ESP_NAMESPACE $GRAFANA_NAMESPACE

ESP_PLUGIN_VERSION="${ESP_PLUGIN_VERSION#v}"
ESP_PLUGIN_SOURCE="https://github.com/sassoftware/grafana-esp-plugin/releases/download/v$ESP_PLUGIN_VERSION/sasesp-plugin-$ESP_PLUGIN_VERSION.zip"

TEMPLATE_ESP_PLUGIN_VAR_11="GF_INSTALL_PLUGINS"
PLUGIN_STRING_GRAFANA_11="${ESP_PLUGIN_SOURCE};sasesp-plugin,volkovlabs-image-panel"

TEMPLATE_ESP_PLUGIN_VAR_12="GF_PLUGINS_PREINSTALL_SYNC"
PLUGIN_STRING_GRAFANA_12="sasesp-plugin@${ESP_PLUGIN_VERSION}@${ESP_PLUGIN_SOURCE},volkovlabs-image-panel"

if [ "${OAUTH_TYPE}" == "viya" ]; then

  TEMPLATE_AUTH_URL="https://${ESP_DOMAIN}/SASLogon/oauth/authorize"
  TEMPLATE_TOKEN_URL="https://${ESP_DOMAIN}/SASLogon/oauth/token"
  TEMPLATE_API_URL="https://${ESP_DOMAIN}/SASLogon/userinfo"
  TEMPLATE_SIGNOUT_REDIRECT_URL="https://${ESP_DOMAIN}/SASLogon/logout.do"
  TEMPLATE_OAUTH_SCOPES="* openid profile email sas-event-stream-processing-studio-app.user_impersonation sas-event-stream-manager-app.user_impersonation sas-esp-server-project.user_impersonation"

elif [ "${OAUTH_TYPE}" == "keycloak" ]; then

  TEMPLATE_AUTH_URL="https://${ESP_DOMAIN}/${KEYCLOAK_SUBPATH}/realms/sas-esp/protocol/openid-connect/auth"
  TEMPLATE_TOKEN_URL="https://${ESP_DOMAIN}/${KEYCLOAK_SUBPATH}/realms/sas-esp/protocol/openid-connect/token"
  TEMPLATE_API_URL="https://${ESP_DOMAIN}/${KEYCLOAK_SUBPATH}/realms/sas-esp/protocol/openid-connect/userinfo"
  TEMPLATE_SIGNOUT_REDIRECT_URL="https://${ESP_DOMAIN}/${KEYCLOAK_SUBPATH}/realms/sas-esp/protocol/openid-connect/logout?client_id=${OAUTH_CLIENT_ID}\&post_logout_redirect_uri=https://${ESP_DOMAIN}/grafana/login"
  TEMPLATE_OAUTH_SCOPES="openid profile email"

else

  TEMPLATE_AUTH_URL="https://${ESP_DOMAIN}/uaa/oauth/authorize"
  TEMPLATE_TOKEN_URL="https://${ESP_DOMAIN}/uaa/oauth/token?token_format=jwt"
  TEMPLATE_API_URL="https://${ESP_DOMAIN}/uaa/userinfo"
  TEMPLATE_SIGNOUT_REDIRECT_URL="https://${ESP_DOMAIN}/oauth2/sign_out?rd=https://${ESP_DOMAIN}/uaa/logout.do?redirect=https://${ESP_DOMAIN}/uaa/login"

fi

cat <<EOF
Deployment details:
  ESP domain:          ${ESP_DOMAIN}
  Grafana domain:      ${GRAFANA_DOMAIN}
  OAuth client ID:     ${OAUTH_CLIENT_ID}
  OAuth client secret: ****
Deploying Grafana with values:
  ESP plugin source:   ${ESP_PLUGIN_SOURCE}
EOF

echo "Generating manifests..."
generate_manifests
patch_datasources
patch_nodeselector

if [[ "${DRY_RUN}" == true ]]; then
  echo "Manifests generated"
  exit 0
fi

echo "Create config-map.yaml"
kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/config-map.yaml

if [[ "${ENABLE_DATASOURCES}" == true ]]; then
  echo "Create datasources.yaml"
  kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/grafana-datasources.yaml
fi

if [[ "${INSTALL_GRAFANA}" == true ]]; then
  echo "Installing grafana"
  kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/grafana.yaml
  kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/grafana-pvc.yaml
  kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/grafana-service.yaml
  #No need to patch grafana as it will already be installed with the plugin and config
  if [[ "${CONTOUR_PROXY}" == true ]]; then
    if ! kubectl get HTTPProxy -n "${ESP_NAMESPACE}" sas-httpproxy-root -o json | jq -e '.spec.includes[]? | select(.name=="grafana")' >/dev/null; then
      kubectl patch HTTPProxy -n "${ESP_NAMESPACE}" sas-httpproxy-root --type='json' -p='[{"op": "add", "path": "/spec/includes/-", "value": {"name": "grafana", "namespace": "'${GRAFANA_NAMESPACE}'"}}]'
    fi
    kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/grafana-http-proxy.yaml
  else
    kubectl -n "${GRAFANA_NAMESPACE}" apply -f ./manifests/grafana-ingress.yaml
  fi
  exit 0
fi

echo "Patching deployment/grafana with patch-grafana.yaml"
kubectl -n "${GRAFANA_NAMESPACE}" patch --patch-file ./manifests/patch-grafana.yaml deployment/grafana
