#!/usr/bin/env bash
# R3-R1 hardening tests (no root, no OpenStack, no bash 4 needed):
#   M-27  metadata_proxy_reconfine: an OVN metadata proxy left outside
#         haproxy_t after a policy update is stopped and respawned confined;
#         confined proxies are left alone; a failed respawn fails closed.
#   OVN   the northbound database has no TCP listener and Neutron uses the
#         dedicated Unix socket; set-connection failures stop the run.
#   F-R3-RESUME-1  nova-api gets its own lock_path through
#         OS_NOVA_CONFIG_FILES, and nova.conf keeps /var/lib/nova/tmp.
# Functions are taken out of hagistack by their text and run with stubs.
#
#   bash rocky10.3/tests/test-r3r1-hardening.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
HS="$HERE/../hagistack"
T="$(mktemp -d "${TMPDIR:-/tmp}/hs-r3r1-test.XXXXXX")" && [ -d "$T" ] || { echo "cannot create a temporary directory" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2" | head -15; }
fn() { sed -n "/^$1() {\( .*\)\{0,1\}\$/,/^}\$/p" "$HS"; }
FNS="$(fn wait_for; fn metadata_proxy_stale_pids; fn metadata_proxy_reconfine; fn metadata_proxies_confined)"
for f in metadata_proxy_stale_pids metadata_proxy_reconfine metadata_proxies_confined; do
  grep -q "^$f() {" <<<"$FNS" && pass "$f found in hagistack" || fail "$f found in hagistack"
done

# mkproc <dir> <pid> <exe> <context>: a fake /proc/<pid> entry
mkproc() { mkdir -p "$1/proc/$2/attr"; ln -sf "$3" "$1/proc/$2/exe"; printf '%s\0' "$4" > "$1/proc/$2/attr/current"; }
# run <name> <respawn-context|none> -> OUT RC; kill/systemctl/getenforce are stubs.
# The stub `systemctl restart` respawns each proxy as pid+1000 with the given context.
run() {
  local d="$T/$1"; mkdir -p "$d/pids"
  OUT="$(env -i PATH="$PATH" bash -c '
    set -uo pipefail
    SUDO=""; META_PROXY_PIDS_DIR="$2/pids"; PROC_ROOT="$2/proc"; RESPAWN="$3"
    die() { echo "DIE: $*"; exit 1; }
    log_ok() { echo "OK: $*"; }; log_warn() { echo "WARN: $*"; }; log_info() { :; }
    have() { [ "$1" = getenforce ]; }
    getenforce() { echo Enforcing; }
    sleep() { :; }
    kill() { local sig="$1" pid="$2"; echo "KILL $sig $pid" >> "'"$d"'/kills"
             [ "$sig" = -0 ] && { [ -e "$PROC_ROOT/$pid" ]; return; }
             rm -rf "$PROC_ROOT/$pid"; }
    systemctl() { echo "SYSTEMCTL $*" >> "'"$d"'/systemctl"
      [ "$1 $2" = "restart neutron-ovn-metadata-agent" ] || return 0
      [ "$RESPAWN" = none ] && return 0
      local pf pid; for pf in "$META_PROXY_PIDS_DIR"/*.pid.haproxy; do pid=$(cat "$pf"); [ -e "$PROC_ROOT/$pid" ] && continue
        pid=$((pid+1000)); mkdir -p "$PROC_ROOT/$pid/attr"; ln -sf /usr/sbin/haproxy "$PROC_ROOT/$pid/exe"
        printf "%s\0" "$RESPAWN" > "$PROC_ROOT/$pid/attr/current"; echo "$pid" > "$pf"; done; }
    wait_for() { local limit="$1"; shift 2; local i; for i in 1 2 3; do "$@" && return 0; done; return 1; }
    eval "$1"
    metadata_proxy_reconfine
    echo "RETURNED"
  ' _ "$FNS" "$d" "$2" 2>&1)"; RC=$?
}
U=system_u:system_r:unconfined_service_t:s0; H=system_u:system_r:haproxy_t:s0

# 1: a proxy in unconfined_service_t (P3-E/10.2 left-over) is stopped and respawned in haproxy_t
mkproc "$T/c1" 101 /usr/sbin/haproxy "$U"; mkdir -p "$T/c1/pids"; echo 101 > "$T/c1/pids/net1.pid.haproxy"
run c1 "$H"
if [ "$RC" -eq 0 ] && grep -q "KILL -TERM 101" "$T/c1/kills" && grep -q "restart neutron-ovn-metadata-agent" "$T/c1/systemctl" \
   && [ "$(cat "$T/c1/pids/net1.pid.haproxy")" = 1101 ] && grep -q "restarted in haproxy_t" <<<"$OUT"; then
  pass "unconfined proxy is stopped and respawned in haproxy_t"
else fail "unconfined proxy is stopped and respawned in haproxy_t" "rc=$RC $OUT"; fi

# 2: mixed: only the unconfined one is stopped
mkproc "$T/c2" 201 /usr/sbin/haproxy "$H"; mkproc "$T/c2" 202 /usr/sbin/haproxy "$U"; mkdir -p "$T/c2/pids"
echo 201 > "$T/c2/pids/a.pid.haproxy"; echo 202 > "$T/c2/pids/b.pid.haproxy"
run c2 "$H"
if [ "$RC" -eq 0 ] && grep -q "KILL -TERM 202" "$T/c2/kills" && ! grep -q "KILL -TERM 201" "$T/c2/kills"; then
  pass "mixed: only the unconfined proxy is stopped"
else fail "mixed: only the unconfined proxy is stopped" "rc=$RC $OUT"; fi

# 3: all confined: nothing is stopped, the agent is not restarted
mkproc "$T/c3" 301 /usr/sbin/haproxy "$H"; mkdir -p "$T/c3/pids"; echo 301 > "$T/c3/pids/a.pid.haproxy"
run c3 "$H"
if [ "$RC" -eq 0 ] && [ ! -e "$T/c3/kills" ] && [ ! -e "$T/c3/systemctl" ] && grep -q "none outside haproxy_t" <<<"$OUT"; then
  pass "confined proxies are left alone"
else fail "confined proxies are left alone" "rc=$RC $OUT"; fi

# 4: the respawned proxy is again unconfined: fail closed
mkproc "$T/c4" 401 /usr/sbin/haproxy "$U"; mkdir -p "$T/c4/pids"; echo 401 > "$T/c4/pids/a.pid.haproxy"
run c4 "$U"
if [ "$RC" -ne 0 ] && grep -q "DIE: after the restart a metadata proxy is missing or not in haproxy_t" <<<"$OUT"; then
  pass "respawn outside haproxy_t fails closed"
else fail "respawn outside haproxy_t fails closed" "rc=$RC $OUT"; fi

# 5: the agent does not respawn the proxy (needed proxy absent): fail closed
mkproc "$T/c5" 501 /usr/sbin/haproxy "$U"; mkdir -p "$T/c5/pids"; echo 501 > "$T/c5/pids/a.pid.haproxy"
run c5 none
if [ "$RC" -ne 0 ] && grep -q "DIE:" <<<"$OUT"; then pass "missing respawned proxy fails closed"
else fail "missing respawned proxy fails closed" "rc=$RC $OUT"; fi

# 6: a pid file naming another program is not touched
mkproc "$T/c6" 601 /usr/bin/python3 "$U"; mkdir -p "$T/c6/pids"; echo 601 > "$T/c6/pids/a.pid.haproxy"
run c6 "$H"
if [ "$RC" -eq 0 ] && [ ! -e "$T/c6/kills" ]; then pass "a pid file naming a non-haproxy process is ignored"
else fail "a pid file naming a non-haproxy process is ignored" "rc=$RC $OUT"; fi

# --- static checks of the OVN NB and nova-api lock changes
B="$(cat "$HS")"
grep -q 'set-connection "ptcp:${OVN_NB_PORT}' <<<"$B" && fail "no NB TCP listener is configured" || pass "no NB TCP listener is configured"
grep -q 'ovn-nbctl --timeout=10 set-connection "punix:${OVN_NB_NEUTRON_SOCK}" \\' <<<"$B" && pass "NB uses the dedicated Unix socket" || fail "NB uses the dedicated Unix socket"
grep -E 'set-connection .*\|\| true' <<<"$B" >/dev/null && fail "set-connection failures are not ignored" "$(grep -nE 'set-connection .*\|\| true' "$HS")" || pass "set-connection failures are not ignored"
grep -q 'ini_set "$ML2_CONF" ovn ovn_nb_connection "unix:${OVN_NB_NEUTRON_SOCK}"' <<<"$B" && pass "Neutron ML2 uses unix:${OVN_NB_NEUTRON_SOCK:-/run/ovn/ovnnb-neutron.sock}" || fail "Neutron ML2 uses the NB Unix socket"

# R3-R1 reboot finding: ovn-ctl re-owns /run/ovn when it starts ovn-controller,
# so the Neutron socket owners must be restored after both units start. R3-R2
# adds the southbound Neutron socket. Run the real function against temporary
# sockets and a temporary drop-in directory.
TD="$(mktemp -d)"
NB_OUT="$(env -i PATH="$PATH" TD="$TD" HS="$HS" bash -c '
  SUDO=""; HAS_SYSTEMD=0; OVN_NB_NEUTRON_SOCK="$TD/nb.sock"; OVN_SB_NEUTRON_SOCK="$TD/sb.sock"
  die(){ echo "die $*"; exit 1; }; log_ok(){ echo "ok $*"; }; chown(){ :; }
  eval "$(sed -n "/^ovn_nb_neutron_socket() {/,/^}\$/p" "$HS" | sed "s#/etc/systemd/system/#$TD/#")"
  for s in nb sb; do python3 -c "import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])" "$TD/$s.sock"; done
  ovn_nb_neutron_socket; ovn_nb_neutron_socket' 2>&1)"
NC="$(cat "$TD/ovn-controller.service.d/10-hagistack-nb-socket.conf" 2>/dev/null)"
NN="$(cat "$TD/ovn-northd.service.d/10-hagistack-nb-socket.conf" 2>/dev/null)"
RESTORE='for s in /run/ovn/ovnnb-neutron.sock /run/ovn/ovnsb-neutron.sock; do [ -S $$s ] && chown root:neutron $$s && chmod 0660 $$s; done; exit 0'
if grep -qF "$RESTORE" <<<"$NC" \
   && ! grep -q "sleep" <<<"$NC" \
   && grep -qF 'for i in {1..100}; do [ -S /run/ovn/ovnnb-neutron.sock ] && [ -S /run/ovn/ovnsb-neutron.sock ] && break' <<<"$NN" \
   && grep -qF "$RESTORE" <<<"$NN" \
   && ! grep -E '[^$]\$s( |;|$)' <<<"$NC$NN" >/dev/null \
   && [ "$(grep -c 'drop-in installed' <<<"$NB_OUT")" -eq 2 ] \
   && ! grep -q '^die' <<<"$NB_OUT"; then
  pass "NB and SB Neutron socket owners are restored after ovn-northd and ovn-controller start (systemd \$\$ escaping, idempotent)"
else fail "NB and SB Neutron socket owners are restored after ovn-northd and ovn-controller start (systemd \$\$ escaping, idempotent)" "$NB_OUT | $NC | $NN"; fi
rm -rf "$TD"
grep -q 'tcp:127.0.0.1:${OVN_NB_PORT}' <<<"$B" && fail "no client uses NB over TCP" || pass "no client uses NB over TCP"
[ "$(grep -c '^    metadata_proxy_reconfine$' "$HS")" -eq 2 ] && pass "reconfine runs after the metadata agent starts (AIO/controller and compute)" || fail "reconfine called twice"
grep -q 'Environment="OS_NOVA_CONFIG_FILES=api-paste.ini;nova.conf;nova-api-lock.conf"' <<<"$B" && pass "httpd passes OS_NOVA_CONFIG_FILES to nova-api" || fail "httpd passes OS_NOVA_CONFIG_FILES"
grep -q 'ini_set "$NOVA_CONF" oslo_concurrency lock_path /var/lib/nova/tmp' <<<"$B" && pass "nova.conf keeps lock_path /var/lib/nova/tmp for the other services" || fail "nova.conf lock_path"
grep -q '^lock_path = /var/lib/nova/api-lock' <<<"$B" && pass "nova-api-lock.conf points at /var/lib/nova/api-lock" || fail "nova-api-lock.conf content"
grep -q '\*:nova_api_lock_t:\*' <<<"$B" && pass "the lock directory label is verified (fail closed)" || fail "lock directory label verification"

# --- R3-R1 path B finding: khepri_db enabled is refused only on a 3.x broker
SS="$(fn upgrade_stop_services)"
KB="$(sed -n '/case "$rmq_cls" in/,/esac/p' <<<"$SS")"
if grep -q 'rmq_cls="$(rabbitmq_runtime_class)"' <<<"$SS" && grep -q '^            old)$' <<<"$KB" \
   && grep -q 'khepri_db is already enabled on 3.13' <<<"$KB" \
   && grep -q 'intermediate|final) ;;' <<<"$KB" && grep -q "unexpected RabbitMQ/Erlang runtime" <<<"$KB"; then
  pass "khepri refusal applies to the old 3.13 runtime only; 4.x continues; unknown runtime refuses"
else fail "khepri refusal applies to the old 3.13 runtime only; 4.x continues; unknown runtime refuses" "$KB"; fi

# --- F-R3R1-A1: legacy queues holding messages are refused before the backup
PF="$(fn wait_for; fn rabbitmq_legacy_queues_with_messages_precheck)"
pq() { env -i PATH="$PATH" QRC="$QRC" QOUT="$QOUT" bash -c '
  SUDO=""; die() { echo "DIE: $*"; exit 1; }; log_ok() { echo "OK: $*"; }
  rabbitmqctl() { [ "$QRC" = 0 ] || return "$QRC"; printf "%b" "$QOUT"; }
  eval "$1"; rabbitmq_legacy_queues_with_messages_precheck; echo RETURNED' _ "$PF" 2>&1; }
o="$(QRC=0 QOUT='q1\tquorum\ttrue\tfalse\t5\nq2\tclassic\ttrue\tfalse\t0\nq3\tstream\ttrue\tfalse\t9\n' pq)"
grep -q RETURNED <<<"$o" && pass "precheck: quorum/stream with messages and empty classic queues pass" || fail "precheck: normal case" "$o"
o="$(QRC=0 QOUT='q1\tquorum\ttrue\tfalse\t0\nlegacy.x\tclassic\ttrue\tfalse\t1\n' pq)"
grep -q "DIE: legacy RabbitMQ queue(s) that the upgrade would delete still hold messages: 'legacy.x' (1). Nothing was changed" <<<"$o" && ! grep -q RETURNED <<<"$o" \
  && pass "precheck: classic queue with a message refuses before any change" || fail "precheck: classic queue with a message" "$o"
o="$(QRC=0 QOUT='legacy.y\tclassic\ttrue\tfalse\t\n' pq)"
grep -q "DIE: cannot read the message count" <<<"$o" && pass "precheck: unreadable message count refuses" || fail "precheck: unreadable count" "$o"
o="$(QRC=2 QOUT='' pq)"
grep -q "DIE: could not list RabbitMQ queues" <<<"$o" && pass "precheck: rabbitmqctl failure refuses" || fail "precheck: rabbitmqctl failure" "$o"
grep -q '^        rabbitmq_legacy_queues_with_messages_precheck$' <<<"$SS" \
  && [ "$(grep -n 'rabbitmq_legacy_queues_with_messages_precheck$' <<<"$SS" | cut -d: -f1)" -lt "$(grep -n 'install -d -m 0700 "$UPGRADE_DIR"' <<<"$SS" | cut -d: -f1)" ] \
  && pass "precheck runs in stop_services before the upgrade directory/backup is written" || fail "precheck placement"

# --- B-1: the shipped transition allowlist (exact pairs, fail closed)
TR="$(grep '^UPGRADE_ALLOWED_TRANSITIONS=' "$HS"; fn upgrade_transition_old_listed; fn upgrade_transition_allowed)"
R102=0b61c809ad2e90d5ab07502ae0732aaf61475278b032585cc98d9418c1f62000
P3E=153c0f0af37f11bac566daea23b25b2493d2ce62b3a4266f7738f55ed0da9c90
R3=f689ef48e2e72095bd9b6a3bd9d5f0f822b63e7d341793e841388797d17f269a
FINAL=95fdfe6b4c9570874d99dea98a636065ce579fe79dfe43bcfb795fced88f94b3
SUPERSEDED=276bd19e7d5f9e45d9edbd0fad46cb5857ebff4095d2bf3f0a06687f7fb0ee47
TOUT="$(env -i PATH="$PATH" bash -c '
  die() { echo "DIE: $*"; exit 1; }; eval "$1"
  a() { upgrade_transition_allowed "$1" "$2" && echo "ALLOW $3" || echo "DENY $3"; }
  a "$2" "$5" r102-final; a "$3" "$5" p3e-final
  a "$2" "$3" r102-p3e; a "$4" "$5" r3-final; a "$2" "$4" r102-r3; a "$5" "$5" final-final
  a "$2" 1111111111111111111111111111111111111111111111111111111111111111 r102-unknown
  a "$2" "$6" r102-superseded-1.0.0-4-candidate
  a "${2^^}" "$5" r102-uppercase; a "$2" "${5:0:63}" r102-truncated
  upgrade_transition_old_listed "$4" && echo "OLDLISTED r3" || echo "OLDUNLISTED r3"
  set -- $UPGRADE_ALLOWED_TRANSITIONS; echo "COUNT $#"
' _ "$TR" "$R102" "$P3E" "$R3" "$FINAL" "$SUPERSEDED" 2>&1)"
want="ALLOW r102-final
DENY p3e-final
DENY r102-p3e
DENY r3-final
DENY r102-r3
DENY final-final
DENY r102-unknown
DENY r102-superseded-1.0.0-4-candidate
DENY r102-uppercase
DENY r102-truncated
OLDUNLISTED r3
COUNT 1"
[ "$TOUT" = "$want" ] && pass "shipped allowlist: exactly 10.2->final (R3-R2: internal P3-E->final removed); every other pair refused" \
  || fail "shipped allowlist: exactly 10.2->final (R3-R2: internal P3-E->final removed); every other pair refused" "$TOUT"

echo
echo "result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
