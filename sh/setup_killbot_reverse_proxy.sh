#!/bin/bash
#
# Reverse proxy for the site.
#
# Usage: sudo bash setup_killbot_reverse_proxy.sh [-y] SITE_DOMAIN
#
#   -y  skip the "Enter..." pause after instructions (unattended)
#
# /opt/killbot/killbot_revers                        — shared Killbot backends (created by kb_install.sh)
# /opt/killbot/settings/SITE/killbot_revers          — rebuilt on every run: r1.SITE:backend, r2.SITE:backend, …
#
set -euo pipefail

require_kb_status() {
    if [[ "${KB_STATUS_CHECKED:-0}" == "1" ]]; then
        return 0
    fi
    local kb_bin=""
    if command -v kb >/dev/null 2>&1; then
        kb_bin="$(command -v kb)"
    elif [[ -x /usr/local/bin/kb ]]; then
        kb_bin="/usr/local/bin/kb"
    elif [[ -x /etc/init.d/kb ]]; then
        kb_bin="/etc/init.d/kb"
    else
        echo "ERROR: kb is not installed; aborting $(basename "$0")" >&2
        exit 1
    fi
    echo "Checking kb status..."
    if ! "$kb_bin" status; then
        echo "ERROR: kb status failed; aborting $(basename "$0")" >&2
        exit 1
    fi
    KB_STATUS_CHECKED=1
    export KB_STATUS_CHECKED
}

require_kb_status

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _dns_hint in "${_SCRIPT_DIR}/dns_provider_hint.sh" "/opt/killbot/dns_provider_hint.sh"; do
    if [[ -f "${_dns_hint}" ]]; then
        # shellcheck source=dns_provider_hint.sh disable=SC1091
        source "${_dns_hint}"
        break
    fi
done
unset _dns_hint

# Check proxy A records only via a public resolver (Google DNS by default)
DNSServer="${DNSServer:-8.8.8.8}"
GLOBAL_BACKENDS_FILE="${GLOBAL_BACKENDS_FILE:-/opt/killbot/killbot_revers}"
SETTINGS_BASE="${SETTINGS_BASE:-/opt/killbot/settings}"
PROXY_LABEL_PREFIX=r
AUTO_YES=0

usage() {
    echo "Usage: sudo bash $0 [-y] SITE_DOMAIN"
    echo "  -y  skip the "Enter..." pause after instructions (unattended)"
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)
            AUTO_YES=1
            shift
            ;;
        -h|--help)
            usage
            ;;
        -*)
            echo "ERROR: unknown parameter: $1"
            usage
            ;;
        *)
            if [[ -n "${SITE_DOMAIN:-}" ]]; then
                echo "ERROR: extra argument: $1"
                usage
            fi
            SITE_DOMAIN="${1,,}"
            SITE_DOMAIN="${SITE_DOMAIN#https://}"
            SITE_DOMAIN="${SITE_DOMAIN#http://}"
            SITE_DOMAIN="${SITE_DOMAIN%%/*}"
            SITE_DOMAIN="${SITE_DOMAIN#www.}"
            shift
            ;;
    esac
done

[[ -n "${SITE_DOMAIN:-}" ]] || usage

if [[ ! "$SITE_DOMAIN" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]; then
    echo "ERROR: invalid domain: ${SITE_DOMAIN}"
    exit 1
fi

SITE_DIR="${SETTINGS_BASE}/${SITE_DOMAIN}"
SITE_REVERS="${SITE_DIR}/killbot_revers"
SSL_KILLBOT_DIR="/opt/killbot/ssl/${SITE_DOMAIN}"
SSL_CERT="${KB_REVERSE_PROXY_CERT:-${SSL_KILLBOT_DIR}/fullchain.pem}"
SSL_KEY="${KB_REVERSE_PROXY_KEY:-${SSL_KILLBOT_DIR}/privkey.pem}"

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Run as root: sudo $0 SITE_DOMAIN"
    exit 1
fi

for cmd in dig curl openssl; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: $cmd is required"; exit 1; }
done

site_killbot_ssl_cert_ok() {
    [[ -f "${SSL_CERT}" && -f "${SSL_KEY}" ]]
}

site_killbot_ssl_wildcard_ok() {
    site_killbot_ssl_cert_ok && is_wildcard_cert "${SSL_CERT}" "${SITE_DOMAIN}"
}

killbot_ssl_fail_reason() {
    if ! site_killbot_ssl_cert_ok; then
        echo "certificate not found in ${SSL_KILLBOT_DIR}/ (need fullchain.pem and privkey.pem)"
        return 0
    fi
    echo "certificate found, but it is not a wildcard (*.${SITE_DOMAIN})"
}

remove_site_checked_file() {
    local checked_file="${SITE_DIR}/killbot_revers_checked"
    if [[ -f "$checked_file" ]]; then
        rm -f "$checked_file"
        echo "Removed ${checked_file}"
    fi
}

fail_wildcard_cert_required() {
    local reason="$1"
    echo "ERROR: proxy subdomains require a wildcard certificate (*.${SITE_DOMAIN})." >&2
    echo "       Place fullchain.pem and privkey.pem in the directory:" >&2
    echo "       ${SSL_KILLBOT_DIR}/" >&2
    if [[ -n "$reason" ]]; then
        echo "       ${reason}" >&2
    fi
}

ensure_killbot_wildcard_ssl_or_abort() {
    local reason=""

    if site_killbot_ssl_wildcard_ok; then
        return 0
    fi

    reason="$(killbot_ssl_fail_reason)"
    remove_site_checked_file
    fail_wildcard_cert_required "$reason"
    exit 1
}

# SAN *.domain in fullchain.pem
is_wildcard_cert() {
    local certfile="$1"
    local domain="$2"
    local n
    if [[ ! -f "$certfile" ]]; then
        return 1
    fi
    mapfile -t dns_entries < <(openssl x509 -in "$certfile" -noout -text 2>/dev/null | grep -oP 'DNS:[^,]+' | sed 's/^DNS://' || true)
    for n in "${dns_entries[@]}"; do
        if [[ "$n" == "*.${domain}" ]]; then
            return 0
        fi
    done
    return 1
}

get_server_public_ip() {
    local ip
    ip="$(curl -fsS --max-time 10 http://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -n "$ip" ]] || ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    echo "$ip"
}

dig_a_records() {
    local domain="$1" line
    while IFS= read -r line; do
        line="$(echo "$line" | tr -d '\r' | tr -d '[:space:]')"
        [[ -n "$line" && "$line" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && echo "$line"
    done < <(dig @"${DNSServer}" +short +time=5 +tries=2 "${domain}" A 2>/dev/null)
}

collect_a_ips() {
    local domain="$1"
    local -n _out=$2
    _out=()
    mapfile -t _out < <(dig_a_records "$domain")
}

a_list_contains_ip() {
    local needle="$1"
    shift
    local ip
    for ip in "$@"; do
        [[ "$ip" == "$needle" ]] && return 0
    done
    return 1
}

format_a_ips_list() {
    local -a ips=("$@")
    if [[ ${#ips[@]} -eq 0 ]]; then
        echo "(no A via @${DNSServer})"
        return 0
    fi
    (IFS=', '; echo "${ips[*]}")
}

# One dig check per proxy: both log status and the result (no second pass)
verify_all_proxies_dns() {
    local server_ip="$1" proxy status resolved
    local -a ips=()
    local all_ok=1

    DNS_OK_PROXIES=()
    DNS_FAILED_PROXIES=()

    [[ ${#SITE_PROXIES[@]} -gt 0 ]] || return 1

    echo "DNS check via dig @${DNSServer} (A records must include ${server_ip}, extra A records are allowed):"
    for proxy in "${SITE_PROXIES[@]}"; do
        collect_a_ips "$proxy" ips
        resolved="$(format_a_ips_list "${ips[@]}")"
        if a_list_contains_ip "$server_ip" "${ips[@]}"; then
            status="OK"
            DNS_OK_PROXIES+=("$proxy")
        else
            status="FAIL"
            all_ok=0
            DNS_FAILED_PROXIES+=("$proxy")
        fi
        echo "  ${status}  ${proxy}  ->  ${resolved}"
    done
    echo

    [[ "$all_ok" -eq 1 ]]
}

strip_scheme() {
    local u="$1"
    u="${u#https://}"; u="${u#http://}"; u="${u%%/*}"
    echo "${u,,}"
}

ensure_global_backends() {
    if [[ -s "${GLOBAL_BACKENDS_FILE}" ]]; then
        return 0
    fi
    echo "ERROR: ${GLOBAL_BACKENDS_FILE} is missing or empty." >&2
    echo "       Create it with Killbot backends (one host per line), then re-run." >&2
    echo "       The installer writes the default list to this file." >&2
    exit 1
}

read_global_backends() {
    GLOBAL_BACKENDS=()
    local line host
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(echo "$line" | tr -d '[:space:]')"
        [[ -z "$line" ]] && continue
        case "$line" in
            https://*|http://*) ;;
            *:*) line="${line#*:}" ;;
        esac
        host="$(strip_scheme "$line")"
        [[ "$host" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || continue
        GLOBAL_BACKENDS+=("$host")
        if [[ ${#GLOBAL_BACKENDS[@]} -ge 6 ]]; then break; fi
    done < "${GLOBAL_BACKENDS_FILE}"
}

proxy_is_current() {
    local needle="$1" proxy
    for proxy in "${SITE_PROXIES[@]}"; do
        [[ "$proxy" == "$needle" ]] && return 0
    done
    return 1
}

prune_site_checked_file() {
    local checked_file="${SITE_DIR}/killbot_revers_checked"
    local tmp line host kept=0
    [[ -f "$checked_file" ]] || return 0

    tmp="$(mktemp)"
    while IFS= read -r line || [[ -n "$line" ]]; do
        host="$(strip_scheme "$line")"
        if proxy_is_current "$host"; then
            printf '%s\n' "$line" >> "$tmp"
            kept=1
        fi
    done < "$checked_file"

    if [[ "$kept" -eq 0 ]]; then
        rm -f "$checked_file" "$tmp"
        echo "Removed ${checked_file}"
    elif ! cmp -s "$tmp" "$checked_file"; then
        mv -f "$tmp" "$checked_file"
        echo "Updated ${checked_file}"
    else
        rm -f "$tmp"
    fi
}

wait_for_enter() {
    [[ "$AUTO_YES" == "1" ]] && return 0
    if [[ -r /dev/tty ]]; then
        read -r -p "Enter... " _ </dev/tty
    else
        read -r -p "Enter... " _ || true
    fi
}

print_dns_instructions() {
    local server_ip="$1"
    local proxy dns_where=""

    if declare -F dns_registrar_hint_ru >/dev/null 2>&1; then
        dns_where="$(dns_registrar_hint_ru "${SITE_DOMAIN}")"
        echo "${dns_where}."
        echo
    fi

    echo "In DNS for domain ${SITE_DOMAIN} create the following subdomains"
    echo "and add an A record to Killbot IP ${server_ip} (other A records to the same host are allowed):"
    echo
    for proxy in "${SITE_PROXIES[@]}"; do
        echo "  ${proxy}  A  ${server_ip}"
    done
    echo
    echo "Or a wildcard (one A ${server_ip} among *.${SITE_DOMAIN} records is enough):"
    echo "  *.${SITE_DOMAIN}  A  ${server_ip}"
    echo
    echo "This hides Killbot behind your site domains."
    echo "Subdomain names are fixed: ${PROXY_LABEL_PREFIX}1, ${PROXY_LABEL_PREFIX}2, … (see ${SITE_REVERS})."
    echo "Format of ${SITE_REVERS}: proxy.${SITE_DOMAIN}:backend (for check_killbot_reverse_proxy.sh)."
    echo
    echo "Manual check: dig @${DNSServer} +short r1.${SITE_DOMAIN} A"
    echo
    echo "After DNS is set, run again:"
    if [[ "$AUTO_YES" == "1" ]]; then
        echo "  sudo bash $0 ${SITE_DOMAIN} -y"
    else
        echo "  sudo bash $0 ${SITE_DOMAIN}"
    fi
    echo
    wait_for_enter
}

GLOBAL_BACKENDS=()
SITE_PROXIES=()
DNS_OK_PROXIES=()
DNS_FAILED_PROXIES=()

ensure_global_backends
read_global_backends
if [[ ${#GLOBAL_BACKENDS[@]} -eq 0 ]]; then
    echo "ERROR: no valid proxy backends in ${GLOBAL_BACKENDS_FILE}" >&2
    exit 1
fi
for i in "${!GLOBAL_BACKENDS[@]}"; do
    SITE_PROXIES+=("${PROXY_LABEL_PREFIX}$((i + 1)).${SITE_DOMAIN}")
done

SERVER_IP="${KB_REVERSE_PROXY_SERVER_IP:-$(get_server_public_ip)}"
[[ -n "$SERVER_IP" ]] || { echo "ERROR: failed to detect the server IP"; exit 1; }

if ! verify_all_proxies_dns "$SERVER_IP"; then
    if [[ ${#DNS_OK_PROXIES[@]} -eq 0 ]]; then
        remove_site_checked_file
    fi
    print_dns_instructions "$SERVER_IP"
    exit 1
fi
ensure_killbot_wildcard_ssl_or_abort

mkdir -p "$SITE_DIR"
tmp="$(mktemp "${SITE_REVERS}.XXXXXXXX")"
trap 'rm -f -- "$tmp"' EXIT
for i in "${!SITE_PROXIES[@]}"; do
    printf '%s:%s\n' "${SITE_PROXIES[i]}" "${GLOBAL_BACKENDS[i]}" >> "$tmp"
done
if ! cmp -s "$tmp" "$SITE_REVERS"; then
    chmod 644 "$tmp"
    mv -fT -- "$tmp" "$SITE_REVERS"
fi
prune_site_checked_file
echo "OK ${SITE_DOMAIN} — DNS and wildcard certificate verified (${SITE_REVERS})"
