#!/usr/bin/env bash

set -e -o pipefail -o nounset

ESP_NAMESPACE="${1}"
GRAFANA_NAMESPACE="${2:-${ESP_NAMESPACE}}"
OAUTH_CLIENT_ID="${OAUTH_CLIENT_ID:-sv_client}"; export OAUTH_CLIENT_ID
OAUTH_CLIENT_SECRET="${OAUTH_CLIENT_SECRET:-secret}"; export OAUTH_CLIENT_SECRET

function usage () {
    echo "Usage: ${0} <viya-namespace> <grafana-namespace>" >&2
    exit 1
}

[ -z "${KUBECONFIG-}" ] && {
    echo "KUBECONFIG environment variable unset." >&2
    exit 1
}

[ -z "${ESP_NAMESPACE-}" ] && {
    echo "Usage: ${0} <esp-namespace> <grafana-namespace>" >&2
    exit 1
}

#Work out the domain names
. get-domain-name.sh $ESP_NAMESPACE $GRAFANA_NAMESPACE

function fetch_ksa_token () {
    _token=$(kubectl -n "${ESP_NAMESPACE}" exec -c grafana deployment/grafana -- sh -c 'cat /var/run/secrets/kubernetes.io/serviceaccount/token' 2>/dev/null)

    [ -z "${_token}" ] && {
        echo >&2 "Failed to fetch KSA token"
        return 1
    }

    echo ${_token}
}

function fetch_saslogon_token () {
    [ -z "${VIYA_USERNAME-}" ] && {
        echo "VIYA_USERNAME environment variable unset." >&2
        exit 1
    }

    [ -z "${VIYA_PASSWORD-}" ] && {
        echo "VIYA_PASSWORD environment variable unset." >&2
        exit 1
    }

    _resp=$(curl -k -X POST "https://$ESP_DOMAIN/SASLogon/oauth/token" \
        -H "Content-Type: application/x-www-form-urlencoded" \
        --data-urlencode "client_id=sas.cli" \
        --data-urlencode "grant_type=password" \
        --data-urlencode "username=${VIYA_USERNAME}" \
        --data-urlencode "password=${VIYA_PASSWORD}")

    echo "${_resp}" | jq -r '.access_token'
}

function fetch_token () {
    # Default: use username/pass; use KSA if deploying to viya namespace
    if [ "${GRAFANA_NAMESPACE}" == "${ESP_NAMESPACE}" ]; then
        fetch_ksa_token
    else
        fetch_saslogon_token
    fi
}

function register_oauth_client () {
    _token="$(fetch_token)"

    _redirecturl="https://${GRAFANA_DOMAIN}/grafana/login/generic_oauth"

    _body='{
        "scope": [
            "*",
            "sas-event-stream-processing-studio-app.user_impersonation",
            "sas-event-stream-manager-app.user_impersonation",
            "sas-esp-server-project.user_impersonation"
        ],
        "client_id": "'"${OAUTH_CLIENT_ID}"'",
        "client_secret": "'"${OAUTH_CLIENT_SECRET}"'",
        "authorized_grant_types": ["authorization_code"],
        "redirect_uri": ["'"${_redirecturl}"'"],
        "autoapprove": ["true"],
        "name": "Grafana"
    }'

    # Use appropriate auth header based on authentication mode
        if [ "${GRAFANA_NAMESPACE}" == "${ESP_NAMESPACE}" ]; then
            # KSA mode: use custom header
            _resp=$(curl -v -k -X POST "https://$ESP_DOMAIN/SASLogon/oauth/clients" \
                -H 'Content-Type: application/json' \
                -H "X-K8S-SERVICE-ACCOUNT-TOKEN: ${_token}" \
                -d "${_body}")
        else
            _resp=$(curl -k -X POST "https://$ESP_DOMAIN/SASLogon/oauth/clients" \
                -H 'Content-Type: application/json' \
                -H "Authorization: Bearer ${_token}" \
                -d "${_body}")
        fi

    regex_error="error"
    if [[ "${_resp}" =~ $regex_error ]]; then
       error=$(echo "${_resp}" | jq -r '.error')
       error_description=$(echo "${_resp}" | jq -r '.error_description')
       echo >&2 "Failed to register Grafana as OAuth client"
       echo >&2 "${error}: ${error_description}"

    else
       echo "Grafana registered as OAuth client"
    fi

}

cat <<EOF
OAuth details:
  ESP Domain:         ${ESP_DOMAIN}
  Grafana Domain:      ${GRAFANA_DOMAIN}
  OAuth client ID:     ${OAUTH_CLIENT_ID}
  OAuth client secret: ****
EOF

register_oauth_client
