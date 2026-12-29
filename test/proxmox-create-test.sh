#!/bin/sh
# Smoke tests for bin/proxmox-create.
#
# Hermetic: test/fakebin puts a fake `curl` (canned PVE API) on PATH,
# with fake `openssl`/`dig`/`sleep` so post-create polling is instant.
# Pure functions are driven by sourcing the script with
# PROXMOX_CREATE_SOURCE_ONLY=1 (the hook at the bottom of the script).
#
# Run: sh test/proxmox-create-test.sh
set -Cue

g_root=$(cd -- "$(dirname -- "$0")/.." && pwd)
g_script="${g_root}/bin/proxmox-create"
g_tmp="${g_root}/agents/tmp/proxmox-create-test"

export FAKE_PVE_LOG="${g_tmp}/api.log"
export FAKE_PVE_RESOURCES="${g_tmp}/pve-resources.json"
export FAKE_PVE_NODES="${g_tmp}/pve-nodes.json"
export FAKE_PVE_IMPORT="${g_tmp}/pve-import.json"
export FAKE_PVE_SNIPPETS="${g_tmp}/pve-snippets.json"

fn_fixture() {
	# fn_fixture <json-file-path> <json>: (re)write a canned API response
	rm -f "$1"
	printf '%s' "$2" > "$1"
}

fn_new_log() {
	# fn_new_log: reset the shared API call log (noclobber-safe)
	rm -f "${FAKE_PVE_LOG}"
	: > "${FAKE_PVE_LOG}"
}

fn_cleanup() {
	rm -rf "${g_tmp}"
}
trap fn_cleanup EXIT

rm -rf "${g_tmp}"
mkdir -p "${g_tmp}"

PATH="${g_root}/test/fakebin:${PATH}"
export PATH

g_passed=0
g_failed=0
g_run_rc=0

fn_pass() {
	g_passed=$((g_passed + 1))
	printf 'ok - %s\n' "$1"
}

fn_fail() {
	g_failed=$((g_failed + 1))
	printf 'not ok - %s\n      %s\n' "$1" "$2" >&2
}

fn_assert_eq() {
	# fn_assert_eq <description> <expected> <actual>
	if test "$2" = "$3"; then
		fn_pass "$1"
	else
		fn_fail "$1" "expected: [$2] actual: [$3]"
	fi
}

fn_assert_contains() {
	# fn_assert_contains <description> <fixed-string> <file>
	if grep -qF -- "$2" "$3"; then
		fn_pass "$1"
	else
		fn_fail "$1" "missing from $3: [$2]"
	fi
}

fn_assert_missing() {
	# fn_assert_missing <description> <extended-regexp> <file>
	if grep -qE -- "$2" "$3"; then
		fn_fail "$1" "unexpected match in $3: [$2]"
	else
		fn_pass "$1"
	fi
}

fn_run() {
	# fn_run <env-file> <stdout-file> <stderr-file> [flags...] <hostname> [keyfile]
	g_run_rc=0
	b_env="$1"
	b_out="$2"
	b_err="$3"
	shift 3
	sh "${g_script}" --env "${b_env}" "$@" \
		> "${b_out}" 2> "${b_err}" || g_run_rc="$?"
}

printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey test@example\n' > "${g_tmp}/id.pub"

cat > "${g_tmp}/base.env" << EOF_ENV
PROXMOX_BASE_URL='https://pve.example:8006/api2/json'
PROXMOX_VNET='ex1vnet1'
PROXMOX_NAMESERVER='127.0.0.1'
PROXMOX_SEARCH_DOMAIN='localdomain'
PROXMOX_TARGET_NODE='pve5'
PROXMOX_ID_PREFIX='12345'
PROXMOX_ID_START='51'
PROXMOX_ID_END='249'
PROXMOX_RESOURCE_POOL='ex1-dev'
PROXMOX_TEMPLATE_STORAGE='cephfs0'
PROXMOX_TEMPLATE_DEFAULT='vztmpl/devuan-5.0-standard_5.0_amd64.tar.gz'
PROXMOX_IMPORT_STORAGE='sharedstor'
PROXMOX_FS_POOL='pool-ex1'
PROXMOX_DATA_POOL='pool-ex1'
# required by goto_env_init even when a key file is a positional arg
PROXMOX_AUTHORIZED_KEYS='https://github.com/example.keys'
DIRECT_IP_DOMAIN='vms.example.com'
PROXMOX_TOKEN_ID='test@pve!test'
PROXMOX_TOKEN_SECRET='00000000-0000-4000-8000-000000000000'
EOF_ENV

cat > "${g_tmp}/default.env" << EOF_ENV
PROXMOX_BASE_URL='https://pve.example:8006/api2/json'
PROXMOX_VNET='ex1vnet1'
PROXMOX_NAMESERVER='127.0.0.1'
PROXMOX_SEARCH_DOMAIN='localdomain'
PROXMOX_TARGET_NODE='pve1'
PROXMOX_ID_PREFIX='1104'
PROXMOX_ID_START='130'
PROXMOX_ID_END='249'
PROXMOX_RESOURCE_POOL='ex1-dev'
PROXMOX_TEMPLATE_STORAGE='cephfs0'
PROXMOX_TEMPLATE_DEFAULT='vztmpl/devuan-5.0-standard_5.0_amd64.tar.gz'
PROXMOX_FS_POOL='pool-ex1'
PROXMOX_DATA_POOL='pool-ex1'
PROXMOX_AUTHORIZED_KEYS='https://github.com/example.keys'
DIRECT_IP_DOMAIN='vms.example.com'
PROXMOX_TOKEN_ID='test@pve!test'
PROXMOX_TOKEN_SECRET='00000000-0000-4000-8000-000000000000'
EOF_ENV

echo "== unit: fn_net_config"

# Source the script to drive the pure functions (test hook).
# shellcheck disable=SC2034 # read by the sourced functions
PROXMOX_CREATE_SOURCE_ONLY=1
# shellcheck disable=SC1090,SC1091 # bin/proxmox-create is checked on its own
. "${g_script}"

# Characterization: the derived path must match the old fn_id_to_net
# output exactly (4-digit prefix scheme, /24, .1 gateway).
b_got=$(fn_net_config 1104 130 '' 24 '')
fn_assert_eq 'derived 4-digit prefix unchanged' \
	'hwaddr=00:52:11:04:01:30,ip=10.11.4.130/24,gw=10.11.4.1' \
	"${b_got}"

# 5-digit prefix: IP arithmetic works; the MAC byte pair overflows
# (documented) — guests outside 110x-1199 should pass --ip.
b_got=$(fn_net_config 12345 22 '' 24 '')
fn_assert_eq 'derived 5-digit prefix IP' \
	'hwaddr=00:52:123:45:00:22,ip=10.123.45.22/24,gw=10.123.45.1' \
	"${b_got}"

# Explicit ip: MAC from the octets as hex, gateway must be explicit.
b_got=$(fn_net_config '' 0 '10.123.45.22' 24 '10.123.45.1')
fn_assert_eq 'explicit ip, hex MAC, explicit gw' \
	'hwaddr=00:52:0a:7b:2d:16,ip=10.123.45.22/24,gw=10.123.45.1' \
	"${b_got}"

b_got=$(fn_net_config '' 0 '192.0.2.50' 24 '192.0.2.1')
fn_assert_eq 'no prefix, hex MAC from ip' \
	'hwaddr=00:52:c0:00:02:32,ip=192.0.2.50/24,gw=192.0.2.1' \
	"${b_got}"

if fn_net_config '' 0 '192.0.2.50' 24 '' 2> /dev/null; then
	fn_fail 'explicit ip without gateway fails' 'expected nonzero exit'
else
	fn_pass 'explicit ip without gateway fails'
fi

echo "== unit: fn_resources_next_index"

# shellcheck disable=SC2034 # read by the sourced functions
my_base_url='https://pve.example:8006/api2/json'
# shellcheck disable=SC2034
my_auth='Authorization: PVEAPIToken=test@pve!test=00000000-0000-4000-8000-000000000000'
# shellcheck disable=SC2034
PROXMOX_ID_START=130
# shellcheck disable=SC2034
PROXMOX_ID_END=249
fn_new_log

fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[]}'
b_got=$(fn_resources_next_index 1104)
fn_assert_eq 'next index on empty cluster is ID_START' '130' "${b_got}"

fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":1104130},{"vmid":2001}]}'
b_got=$(fn_resources_next_index 1104)
fn_assert_eq 'next index skips used suffixes' '131' "${b_got}"

echo "== integration: explicit vmid and network"

fn_fixture "${FAKE_PVE_NODES}" '{"data":[{"node":"pve5"},{"node":"pve1"}]}'

# --vmid taken: error before any create call.
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":12345022},{"vmid":12345023}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-taken" "${g_tmp}/err-taken" \
	--vmid 12345022 --ip 10.123.45.22 --gateway 10.123.45.1 --cidr 24 \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -ne 0; then
	fn_pass 'taken vmid exits nonzero'
else
	fn_fail 'taken vmid exits nonzero' "rc=${g_run_rc}"
fi
fn_assert_contains 'taken vmid says why' 'already in use' "${g_tmp}/err-taken"
fn_assert_missing 'taken vmid makes no create call' '^(POST|PUT)' "${FAKE_PVE_LOG}"

# --target-node outside the old pve1-4 allowlist, absent from the cluster.
fn_fixture "${FAKE_PVE_NODES}" '{"data":[{"node":"pve1"}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-badnode" "${g_tmp}/err-badnode" \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -ne 0; then
	fn_pass 'unknown target node exits nonzero'
else
	fn_fail 'unknown target node exits nonzero' "rc=${g_run_rc}"
fi
fn_assert_contains 'unknown target node says why' 'not found on the cluster' "${g_tmp}/err-badnode"
fn_fixture "${FAKE_PVE_NODES}" '{"data":[{"node":"pve5"},{"node":"pve1"}]}'

# --ip without --gateway is rejected before any API call.
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-nogw" "${g_tmp}/err-nogw" \
	--ip 10.123.45.22 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -ne 0; then
	fn_pass '--ip without --gateway exits nonzero'
else
	fn_fail '--ip without --gateway exits nonzero' "rc=${g_run_rc}"
fi
fn_assert_contains '--ip without --gateway says why' 'requires --gateway' "${g_tmp}/err-nogw"

# Explicit vmid + ip happy path (LXC): no prefix math in net0.
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":12345023}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-lxc" "${g_tmp}/err-lxc" \
	--vmid 12345022 --ip 10.123.45.22 --gateway 10.123.45.1 --cidr 24 \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'explicit vmid LXC run succeeds'
else
	fn_fail 'explicit vmid LXC run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-lxc"
fi
fn_assert_contains 'explicit vmid reported' 'Using explicit VMID 12345022' "${g_tmp}/err-lxc"
fn_assert_contains 'LXC create posts to the right node' \
	'POST https://pve.example:8006/api2/json/nodes/pve5/lxc' "${FAKE_PVE_LOG}"
fn_assert_contains 'LXC net0 uses explicit ip/gw and hex MAC' \
	'DATA net0=name=eth0,bridge=ex1vnet1,hwaddr=00:52:0a:7b:2d:16,ip=10.123.45.22/24,gw=10.123.45.1,rate=91' \
	"${FAKE_PVE_LOG}"
fn_assert_contains 'LXC vmid is the explicit one' 'DATA vmid=12345022' "${FAKE_PVE_LOG}"
fn_assert_contains 'LXC search domain keeps the prefix derivation' \
	'DATA searchdomain=12345.localdomain' "${FAKE_PVE_LOG}"
fn_assert_contains 'LXC nameserver from env' 'DATA nameserver=127.0.0.1' "${FAKE_PVE_LOG}"

# --ip accepts an inline /prefix (CIDR notation); no --cidr needed.
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":12345023}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-inline" "${g_tmp}/err-inline" \
	--vmid 12345022 --ip 10.123.45.22/24 --gateway 10.123.45.1 \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'inline /prefix run succeeds'
else
	fn_fail 'inline /prefix run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-inline"
fi
fn_assert_contains 'inline /prefix applied to net0' \
	'DATA net0=name=eth0,bridge=ex1vnet1,hwaddr=00:52:0a:7b:2d:16,ip=10.123.45.22/24,gw=10.123.45.1,rate=91' \
	"${FAKE_PVE_LOG}"

# An inline /prefix on --ip wins over --cidr.
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":12345023}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-prec" "${g_tmp}/err-prec" \
	--vmid 12345022 --ip 10.123.45.22/16 --gateway 10.123.45.1 --cidr 24 \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'inline /prefix precedence run succeeds'
else
	fn_fail 'inline /prefix precedence run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-prec"
fi
fn_assert_contains 'inline /prefix overrides --cidr' \
	'DATA net0=name=eth0,bridge=ex1vnet1,hwaddr=00:52:0a:7b:2d:16,ip=10.123.45.22/16,gw=10.123.45.1,rate=91' \
	"${FAKE_PVE_LOG}"

# --search-domain is used as-is.
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-sd" "${g_tmp}/err-sd" \
	--vmid 12345022 --ip 10.123.45.22 --gateway 10.123.45.1 --cidr 24 \
	--search-domain fleet.example \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass '--search-domain run succeeds'
else
	fn_fail '--search-domain run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-sd"
fi
fn_assert_contains '--search-domain used as-is' 'DATA searchdomain=fleet.example' "${FAKE_PVE_LOG}"

# vmid, ip, and vlan are each set independently (unrelated ranges): the
# VMID is not in the env prefix, the IP is not prefix-derived, the vlan is
# a tag on the vnet bridge. All three must land as given.
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":1104130}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-indep" "${g_tmp}/err-indep" \
	--vmid 105300001 --ip 10.253.253.5 --gateway 10.253.253.1 --cidr 24 \
	--vlan 53 --target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'independent vmid+ip+vlan run succeeds'
else
	fn_fail 'independent vmid+ip+vlan run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-indep"
fi
fn_assert_contains 'independent: explicit vmid kept' 'DATA vmid=105300001' "${FAKE_PVE_LOG}"
fn_assert_contains 'independent: ip and vlan both applied' \
	'DATA net0=name=eth0,bridge=ex1vnet1,tag=53,hwaddr=00:52:0a:fd:fd:05,ip=10.253.253.5/24,gw=10.253.253.1,rate=91' \
	"${FAKE_PVE_LOG}"

# Explicit vmid WITHOUT ip: the IP is auto-allocated from the prefix, NOT
# derived from the vmid's digits (105300001 % 1000 = 1 would force ...1).
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":1104130}]}'
fn_new_log
fn_run "${g_tmp}/default.env" "${g_tmp}/out-decouple" "${g_tmp}/err-decouple" \
	--vmid 105300001 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'explicit vmid without ip succeeds'
else
	fn_fail 'explicit vmid without ip succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-decouple"
fi
fn_assert_contains 'decoupled: explicit vmid kept' 'DATA vmid=105300001' "${FAKE_PVE_LOG}"
# unit auto-allocated to 131 (1104130 taken); IP is 10.11.4.131, not 10.11.4.1
fn_assert_contains 'decoupled: ip allocated independently of vmid digits' \
	'DATA net0=name=eth0,bridge=ex1vnet1,hwaddr=00:52:11:04:01:31,ip=10.11.4.131/24,gw=10.11.4.1,rate=91' \
	"${FAKE_PVE_LOG}"

# Default path unchanged: prefix 1104, ID_START 130, 1104130 taken -> 1104131.
fn_fixture "${FAKE_PVE_RESOURCES}" '{"data":[{"vmid":1104130}]}'
fn_new_log
fn_run "${g_tmp}/default.env" "${g_tmp}/out-default" "${g_tmp}/err-default" \
	'web-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'default-path run succeeds'
else
	fn_fail 'default-path run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-default"
fi
fn_assert_contains 'default path allocates 1104131' 'DATA vmid=1104131' "${FAKE_PVE_LOG}"
fn_assert_contains 'default path net0 unchanged' \
	'DATA net0=name=eth0,bridge=ex1vnet1,hwaddr=00:52:11:04:01:31,ip=10.11.4.131/24,gw=10.11.4.1,rate=91' \
	"${FAKE_PVE_LOG}"

# KVM with explicit vmid + ip: ipconfig0 carries the explicit address.
fn_fixture "${FAKE_PVE_IMPORT}" '{"data":[{"volid":"sharedstor:import/alpine-3.24.4-x86_64-cloudinit-r0.qcow2"}]}'
fn_new_log
fn_run "${g_tmp}/base.env" "${g_tmp}/out-vm" "${g_tmp}/err-vm" \
	--kvm 'sharedstor:import/alpine-3.24.4-x86_64-cloudinit-r0.qcow2' \
	--civendor none \
	--vmid 12345022 --ip 10.123.45.22 --gateway 10.123.45.1 --cidr 24 \
	--target-node pve5 'fileshare-01' "${g_tmp}/id.pub"
if test "${g_run_rc}" -eq 0; then
	fn_pass 'explicit vmid KVM run succeeds'
else
	fn_fail 'explicit vmid KVM run succeeds' "rc=${g_run_rc}; see ${g_tmp}/err-vm"
fi
fn_assert_contains 'KVM net0 uses hex MAC' \
	'DATA net0=virtio=00:52:0a:7b:2d:16,bridge=ex1vnet1,firewall=1' "${FAKE_PVE_LOG}"
fn_assert_contains 'KVM ipconfig0 uses explicit ip/gw' \
	'DATA ipconfig0=ip=10.123.45.22/24,gw=10.123.45.1' "${FAKE_PVE_LOG}"
fn_assert_contains 'KVM vmid is the explicit one' 'DATA vmid=12345022' "${FAKE_PVE_LOG}"

printf '\n%d passed, %d failed\n' "${g_passed}" "${g_failed}"
if test "${g_failed}" -gt 0; then
	exit 1
fi
