#!/bin/bash
# proxmox_tool.sh – list / start / stop VMs via Proxmox REST API
# Usage:
#   proxmox_tool.sh list                 [name-filter]
#   proxmox_tool.sh start    <vmid|name> [node]
#   proxmox_tool.sh shutdown <vmid|name> [node]     # graceful ACPI shutdown
#   proxmox_tool.sh poweroff <vmid|name> [node]     # stop (immediate poweroff)
#
# Requires:
#	apt install curl jq
#
set -euo pipefail

: "${PROXMOX_URL:?set PROXMOX_URL}"
: "${PROXMOX_TOKENID:?set PROXMOX_TOKENID (user@realm!tokenid)}"
: "${PROXMOX_SECRET:?set PROXMOX_SECRET}"

API="${PROXMOX_URL}/api2/json"
AUTH="Authorization: PVEAPIToken=${PROXMOX_TOKENID}=${PROXMOX_SECRET}"

api() {
    local method=$1 path=$2; shift 2
    echo "+ $method $path $@" >&2
    curl -skf -X "$method" -H "$AUTH" "$API$path" "$@"
}

# ---- task polling --------------------------------------------
wait_task() {                    # wait_task <node> <upid>
    local node=$1 upid=$2 st
    while true; do
        st=$(api GET "/nodes/${node}/tasks/${upid}/status")
        case "$(echo "$st" | jq -r .data.status)" in
            running)
		sleep 2
		;;
            *)
                if [ "$(echo "$st" | jq -r .data.exitstatus)" = "OK" ]; then
                    return 0
                fi
                echo "Task failed:" >&2
                echo "$st" | jq -r '.data.exitstatus, (.data.log[]?.t // empty)' >&2
                return 1
                ;;
        esac
    done
}

# ---- resolve vmid/name -> vmid + node --------------------------
resolve_vm() {                   # resolve_vm <vmid|name> [node]
    local ref=$1 want_node=${2:-} match
    match=$(api GET "/cluster/resources?type=vm" | jq -r --arg ref "$ref" --arg node "$want_node" '.data[]
            | select(.type == "qemu")
            | select($node == "" or .node == $node)
            | select((.vmid|tostring) == $ref or .name == $ref)
            | "\(.vmid) \(.node)"')
    if [ "$(echo "$match" | grep -c .)" -ne 1 ]; then
        echo "ERROR: '$ref' is ambiguous or not found (use a unique vmid or add node)" >&2
        exit 1
    fi
    echo "$match"
}

# ---- list ------------------------------------------------------
do_list() {
    local filter=${1:-}
    api GET "/cluster/resources?type=vm" | jq -r --arg f "$filter" '
        .data[]
        | select(.type == "qemu")
        | select($f == "" or (.name // "" | test($f; "i")))
        | [.vmid, .name, .node, .status,
           (if .template then "template" else "vm" end),
           ((.mem // 0)/1073741824*100 | round/100 | tostring)+" GiB",
           ((.maxmem // 0)/1073741824 | floor | tostring)+" GiB"]
        | @tsv' \
    | sort -n | awk -F'\t' 'BEGIN{
        printf "%-7s %-40s %-12s %-9s %-9s %s\n","VMID","NAME","NODE","STATUS","TYPE","MEM";
      }{ printf "%-7s %-40s %-12s %-9s %-9s %s/%s\n",$1,$2,$3,$4,$5,$6,$7 }'
}

# ---- power actions ---------------------------------------------
do_power() {
    local action=$1 ref=$2 node=${3:-}
    resolved="$(resolve_vm "$ref" "$node")"
    vmid="${resolved%% *}"        # everything before the first space
    vmnode="${resolved##* }"      # everything after the last space
    echo "VM $vmid on $vmnode: $action ..."
    local endpoint
    case $action in
        start)    endpoint="status/start" ;;
        stop)     endpoint="status/stop" ;;
        shutdown) endpoint="status/shutdown" ;;
    esac
    local upid
    upid=$(api POST "/nodes/${vmnode}/qemu/${vmid}/${endpoint}" | jq -r .data)
    wait_task "$vmnode" "$upid"
    echo "done."
}

# ---- main -------------------------------------------------------
case "${1:-help}" in
    list)     shift; do_list "${1:-}" ;;
    start)    shift; do_power start "$@" ;;
    poweroff) shift; do_power stop "$@" ;;
    shutdown) shift; do_power shutdown "$@" ;;
    *) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
