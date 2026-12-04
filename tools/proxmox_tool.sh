#!/bin/bash
# proxmox_tool.sh – list / start / stop VMs via Proxmox REST API
#
# Usage:
#   proxmox_tool.sh list                 [name-filter]
#   proxmox_tool.sh start    <vmid|name> [node]
#   proxmox_tool.sh shutdown <vmid|name> [node]     # graceful ACPI shutdown
#   proxmox_tool.sh poweroff <vmid|name> [node]     # stop (immediate poweroff)
#   proxmox_tool.sh api [GET] [/version] | jq       # print the PVE version, or something else...
#   proxmox_tool.sh templates [name-prefix]         # list vms with template=1
#   proxmox_tool.sh create ...                      # print instructions for creation ...
#
# Requires:
#	apt install curl jq
#
# References:
# - https://pve.proxmox.com/pve-docs/api-viewer/index.html#/version
#
# (C) 2026 j.weigert@heinlein-support.de
# 2026-12-01, - excercise the api, but cannot really create a vm.

set -euo pipefail

: "${PROXMOX_URL:?set PROXMOX_URL}"
: "${PROXMOX_TOKENID:?set PROXMOX_TOKENID (user@realm!tokenid)}"
: "${PROXMOX_SECRET:?set PROXMOX_SECRET}"

PROXMOX_NEXTID_BASE=${PROXMOX_NEXTID_BASE:-7500}

API="${PROXMOX_URL}/api2/json"
AUTH="Authorization: PVEAPIToken=${PROXMOX_TOKENID}=${PROXMOX_SECRET}"

api() {
    local method=$1 path=$2; shift 2
    echo "+ $method $path $@" >&2
    curl -skf -X "$method" -H "$AUTH" "$API$path" "$@" 		# curl may return nonzero and a pipe may fail. beware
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

# ---- create actions -------------------------------------------------------
do_nextid() {
    local base=$1
    # loop with manual increment, to avoid silly semantics in older pve, where it just tests the very base, instead of finding the next free id.
    while true; do
	# here, api calls should not trigger a pipefail
        nextid="$((api GET "/cluster/nextid?vmid=$base" || true) | jq -r .data)"
	test -n "$nextid" && break
	base=$((base + 1))
    done
    echo "$nextid"
}

do_templates() {
    local filter=$1
    echo "NODE	ID	NAME		MAXMEM		MAXDISK"
    api GET /cluster/resources?type=vm |jq --arg filter "$filter" -r '.data[] | select(.template == 1 and (.name | startswith($filter))) | "\(.node) \(.id) \(.name)\t\(.maxmem)\t\(.maxdisk)"'
}

do_create() {
  cat <<EOF
Find a free VMID with e.g.
	$0 nextid 7500

Choose a template from e.g.
	$0 templates debian

Chosse a storage from e.g.
	$0 api GET /storage | jq '.data[]'

Chosse a vm pool from e.g.
	$0 api GET /pools | jq '.data[]'

Choose a node via e.g.
	$0 api GET /nodes | jq -r '.data[] | .id'

Create a new vm from cloning a template and assigning a new name:
	$0 api POST "/nodes/\$NODE_ID/qemu/\$TEMPLATE_ID/clone" -d "newid=\$NEWVM_ID&name=MY_VM_NAME&full=1&storage=\$STORAGE_ID&pool=\$POOL_ID"
or
	u_t="\$(echo \$PROXMOX_TOKENID | sed -e 's/!/ -t /') \$PROXMOX_SECRET"
	proxmox_create_vm.py -u \$u_t -S -s \$NODE_ID \$TEMPLATE_ID \$MY_VM_NAME VLAN_ID IP_MASK GATEWAY

EOF
}

# ---- main -------------------------------------------------------
case "${1:-help}" in
    list)     shift; do_list "${1:-}" ;;
    start)    shift; do_power start "$@" ;;
    poweroff) shift; do_power stop "$@" ;;
    shutdown) shift; do_power shutdown "$@" ;;
    nextid)   shift; do_nextid ${1:-$PROXMOX_NEXTID_BASE} ;;
    templates) shift; do_templates "${1:-}" ;;
    api)      shift; method="${1:-GET}"; path="${2:-/version}"; shift; shift; api $method $path "$@" ;;
    create)   shift; do_create "$@" ;;
    *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
