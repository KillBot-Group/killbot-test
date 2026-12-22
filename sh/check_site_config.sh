#!/bin/bash
set -euo pipefail
[[ $# -eq 1 ]] || exit 1

# A reachable backend does not prove that this KillBot server serves the site.
config_domain=${1,,}
config_domain=${config_domain%.}
config_domain=${config_domain#www.}
if [[ ! "$config_domain" =~ ^[a-z0-9][a-z0-9.-]*$ || "$config_domain" == *..* ]]; then
    printf 'unknown\n'
    exit 0
fi
if [[ ! -f "/etc/apache2/sites-enabled/${config_domain}-killbot.conf" &&
      ! -f "/etc/apache2/sites-enabled/${config_domain}.conf" ]] ||
   [[ ! -f "/etc/nginx/sites-enabled/${config_domain}-killbot.conf" &&
      ! -f "/etc/nginx/sites-enabled/${config_domain}.conf" ]]; then
    printf 'not_configured\n'
    exit 0
fi

printf 'configured\n'
