#!/usr/bin/env bash
set -euo pipefail

CRED_FILE="${1:-}"
PASSWD_DB="/etc/openvpn/users.passwd"

if [[ -z "${CRED_FILE}" || ! -f "${CRED_FILE}" || ! -f "${PASSWD_DB}" ]]; then
    exit 1
fi

USER_VAL="$(sed -n '1p' "${CRED_FILE}" | tr -d '\r\n')"
PASS_VAL="$(sed -n '2p' "${CRED_FILE}" | tr -d '\r\n')"

if [[ -z "${USER_VAL}" || -z "${PASS_VAL}" ]]; then
    exit 1
fi

if grep -Fxq -- "${USER_VAL}:${PASS_VAL}" "${PASSWD_DB}"; then
    exit 0
fi

exit 1
