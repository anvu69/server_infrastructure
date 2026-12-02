#!/bin/bash
set -euo pipefail
umask 077
cd /etc/wireguard

work=$(mktemp -d /etc/wireguard/.wg0-config.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
next=$work/wg0.conf
awk 'NR == FNR { key = $0; next }
     $0 == "PrivateKey = @WIREGUARD_PRIVATE_KEY@" { $0 = "PrivateKey = " key }
     { print }' wg0.key wg0.conf.ansible > "$next"

# Never print either config: both contain the host's private key.
if ! systemctl is-active --quiet wg-quick@wg0.service; then
    if ! cmp -s -- wg0.conf "$next"; then
        mv -f -- "$next" wg0.conf
        printf 'changed\n'
    fi
    exit 0
fi

if ! wg show wg0 public-key >/dev/null 2>&1; then
    mv -f -- "$next" wg0.conf
    systemctl restart wg-quick@wg0.service
    printf 'changed\n'
    exit 0
fi
if cmp -s -- wg0.conf "$next"; then
    exit 0
fi

interface_section() {
    awk '/^\[Peer\]/{exit} NF {print}' "$1"
}
if [[ ! -f wg0.conf ]] || ! cmp -s <(interface_section wg0.conf) <(interface_section "$next"); then
    mv -f -- "$next" wg0.conf
    systemctl restart wg-quick@wg0.service
else
    # `Table = main` tells wg-quick to install explicit routes at startup.
    # syncconf only updates WireGuard, so reconcile those routes on live updates.
    peer_routes() {
        awk -F '[[:space:],=]+' '/^AllowedIPs[[:space:]]*=/ { for (i=2; i<=NF; i++) print $i }' "$1" | sort -u
    }
    peer_routes wg0.conf > "$work/old-routes"
    peer_routes "$next" > "$work/new-routes"
    wg-quick strip "$next" > "$work/stripped.conf"
    while IFS= read -r route; do
        present=$(ip -4 route show table main exact "$route" dev wg0)
        if [[ -z $present ]]; then
            ip -4 route add table main "$route" dev wg0
        fi
    done < "$work/new-routes"
    if ! wg syncconf wg0 "$work/stripped.conf" >/dev/null 2>&1; then
        printf 'Failed to synchronize WireGuard peers on wg0.\n' >&2
        exit 1
    fi
    comm -23 "$work/old-routes" "$work/new-routes" > "$work/removed-routes"
    while IFS= read -r route; do
        present=$(ip -4 route show table main exact "$route" dev wg0)
        if [[ -n $present ]]; then
            ip -4 route del table main "$route" dev wg0
        fi
    done < "$work/removed-routes"
    mv -f -- "$next" wg0.conf
fi
printf 'changed\n'
