#!/bin/bash
#
# Refresh KillBot from the main repository, or from the test repository.
#
# Usage:
#   sudo /opt/killbot/UpdateAll.sh
#   sudo /opt/killbot/UpdateAll.sh main
#   sudo /opt/killbot/UpdateAll.sh test
#   sudo /opt/killbot/UpdateAll.sh latest
#   sudo /opt/killbot/UpdateAll.sh v3.4
#   sudo /opt/killbot/UpdateAll.sh <commit>
#
set -e

KB_MAIN_REPO="KillBot-Group/killbot"
KB_TEST_REPO="KillBot-Group/killbot-test"
REF="${1:-main}"

usage() {
    echo "Usage: $0 [main|test|latest|TAG|BRANCH|COMMIT]"
    echo "  (no arg) / main     installer and files from ${KB_MAIN_REPO}"
    echo "  test                installer and files from ${KB_TEST_REPO}, branch test"
    echo "  latest              installer from GitHub Releases of the main repository"
    echo "  v3.4                installer from that GitHub Release of the main repository"
    echo "  BRANCH / COMMIT     that revision of the main repository"
    exit 1
}

case "$REF" in
    -h|--help) usage ;;
esac

if [[ ! "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || [[ "$REF" == *..* ]]; then
    echo "ERROR: invalid ref: ${REF}"
    usage
fi

is_release_tag() {
    [[ "$1" =~ ^v?[0-9]+(\.[0-9]+)*$ ]]
}

release_tag() {
    local tag="$1"
    [[ "$tag" == v* ]] || tag="v${tag}"
    echo "$tag"
}

installer_url() {
    local ref="$1" tag
    case "$ref" in
        latest|release)
            echo "https://github.com/${KB_GIT_REPO}/releases/latest/download/kb_install.sh"
            ;;
        *)
            if is_release_tag "$ref"; then
                tag="$(release_tag "$ref")"
                echo "https://github.com/${KB_GIT_REPO}/releases/download/${tag}/kb_install.sh"
            else
                echo "https://raw.githubusercontent.com/${KB_GIT_REPO}/${ref}/kb_install.sh"
            fi
            ;;
    esac
}

install_ref() {
    local ref="$1"
    case "$ref" in
        latest|release)
            echo "main"
            ;;
        *)
            if is_release_tag "$ref"; then
                release_tag "$ref"
            else
                echo "$ref"
            fi
            ;;
    esac
}

if [[ "$REF" == "test" ]]; then
    KB_GIT_REPO="${KB_TEST_REPO}"
    KB_GIT_REF="test"
    URL="$(installer_url "test")"
else
    KB_GIT_REPO="${KB_MAIN_REPO}"
    URL="$(installer_url "$REF")"
    KB_GIT_REF="$(install_ref "$REF")"
fi

# Stay next to this script. A shell started elsewhere would delete and run
# a different kbi.sh than the one just downloaded.
cd "$(cd "$(dirname "$0")" && pwd)"

# wget keeps the existing kbi.sh and writes the new installer as kbi.sh.1
# when it will not replace the file. Remove every previous copy first.
rm -f kbi.sh kbi.sh.[0-9]* kb_install.sh kb_install.sh.[0-9]*
echo "Downloading kb_install.sh from ${URL}"
echo "Repository ${KB_GIT_REPO}, ref ${KB_GIT_REF}"
wget -O kbi.sh.new "$URL"
if [[ ! -s kbi.sh.new ]]; then
    echo "ERROR: downloaded installer is empty: ${URL}"
    rm -f kbi.sh.new
    exit 1
fi
mv -f kbi.sh.new kbi.sh
chmod +x kbi.sh
log_dir=/var/log/killbot-installer
install -d -m 0700 -- "$log_dir"
log_file=$(mktemp "$log_dir/update_$(date -u +%Y%m%dT%H%M%SZ)_XXXXXX")
echo "Installer log: $log_file"

set +e
{
    echo "Installing with KB_GIT_REPO=${KB_GIT_REPO} KB_GIT_REF=${KB_GIT_REF}"
    yes '' | sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a KB_GIT_REPO="${KB_GIT_REPO}" KB_GIT_REF="${KB_GIT_REF}" ./kbi.sh
    installer_status=${PIPESTATUS[1]}
    if (( installer_status != 0 )); then
        echo "Installer exit code: $installer_status"
    fi
    exit "$installer_status"
} 2>&1 | tee -- "$log_file"
statuses=("${PIPESTATUS[@]}")
if (( statuses[0] != 0 )); then
    exit "${statuses[0]}"
fi
exit "${statuses[1]}"
