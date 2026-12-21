#!/usr/bin/env bash
# R3-R2 OVN southbound authentication and authorization tests (no root, no
# OpenStack; needs bash 4+, GNU coreutils and OpenSSL 3, i.e. an EL10 host):
#   static     no plain TCP southbound listener or client remains; Neutron on
#              the controller uses its own Unix socket; compute nodes use TLS
#              with their chassis certificate; the listener has the OVN RBAC
#              role ovn-controller; compute checks run before any change.
#   functional the real PKI functions of hagistack (CA, server and chassis
#              certificates, checks, compute-secrets --node, the compute-side
#              loader) with a temporary PKI directory: wrong CA, wrong CN,
#              wrong usage, wrong IP, expired, key mismatch, missing values and
#              bad base64 are refused; key material is never printed.
#   M-34       (R3-R2-R1) no credential value reaches another process's command
#              line or environment, or a shell trace: every command the
#              functions run goes through a recording $SUDO wrapper, and the
#              test looks for the synthetic key in what was recorded. Negative
#              control: HSTACK_TEST_HAGISTACK=<older hagistack> runs the same
#              checks against that file.
#   M-35       (R3-R2-R1) compute-secrets holds the host-wide operation lock
#              (the real lock functions run here): a running operation's
#              scratch directory is never removed, parallel runs never mix
#              keys, SIGPIPE and SIGTERM leave neither a key nor the lock.
# Functions are taken out of hagistack by their text and run with stubs.
#
#   bash rocky10.3/tests/test-r3r2-sb-tls.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
HS="${HSTACK_TEST_HAGISTACK:-$HERE/../hagistack}"
T="$(mktemp -d "${TMPDIR:-/tmp}/hs-r3r2-test.XXXXXX")" && [ -d "$T" ] || { echo "cannot create a temporary directory" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2" | head -15; }
fn() { sed -n "/^$1() {\( .*\)\{0,1\}\$/,/^}\$/p" "$HS"; }
one() { sed -n "/^$1() {.*}\$/p" "$HS"; }
one2() { sed -n "/^$1() {.*} 2>\/dev\/null\$/p" "$HS"; }
B="$(cat "$HS")"

# ------------------------------------------------------------------ static
grep -nE 'ptcp:\$\{OVN_SB_PORT\}|"tcp:\$\{(MGMT_IP|CONTROLLER_IP)\}:\$\{OVN_SB_PORT\}"' "$HS" >/dev/null \
  && fail "no plain TCP southbound listener or client" "$(grep -nE 'ptcp:\$\{OVN_SB_PORT\}|tcp:\$\{(MGMT_IP|CONTROLLER_IP)\}:\$\{OVN_SB_PORT\}' "$HS")" \
  || pass "no plain TCP southbound listener or client"
grep -qF 'set-connection "punix:${OVN_SB_NEUTRON_SOCK}" \' <<<"$B" \
  && grep -qF '"role=ovn-controller" "pssl:${OVN_SB_PORT}:${MGMT_IP}" \' <<<"$B" \
  && pass "SB listeners: Neutron Unix socket, then TLS with RBAC role ovn-controller" \
  || fail "SB listeners: Neutron Unix socket, then TLS with RBAC role ovn-controller"
[ "$(grep -c 'ovn_sb_connection "unix:${OVN_SB_NEUTRON_SOCK}"' "$HS")" -eq 2 ] \
  && pass "controller ML2 and metadata agent use the SB Neutron socket" \
  || fail "controller ML2 and metadata agent use the SB Neutron socket"
grep -qF 'ovn_sb_connection "ssl:${CONTROLLER_IP}:${OVN_SB_PORT}"' <<<"$B" \
  && grep -qF 'ovn ovn_sb_private_key "$OVN_SB_NEUTRON_TLS_DIR/chassis.key"' <<<"$B" \
  && grep -qF 'ovn ovn_sb_certificate "$OVN_SB_NEUTRON_TLS_DIR/chassis.crt"' <<<"$B" \
  && grep -qF 'ovn ovn_sb_ca_cert "$OVN_SB_NEUTRON_TLS_DIR/ca.crt"' <<<"$B" \
  && pass "compute metadata agent uses TLS with the chassis certificate" \
  || fail "compute metadata agent uses TLS with the chassis certificate"
grep -qF 'local sb_remote="unix:${OVN_SB_LOCAL_SOCK}"' <<<"$B" && grep -qF 'sb_remote="ssl:${CONTROLLER_IP}:${OVN_SB_PORT}"' <<<"$B" \
  && pass "ovn-remote: local socket on the controller, TLS on a compute node" \
  || fail "ovn-remote: local socket on the controller, TLS on a compute node"
grep -E 'set-(ssl|connection) .*\|\| true' "$HS" >/dev/null \
  && fail "SSL and listener failures are not ignored" || pass "SSL and listener failures are not ignored"
grep -qF 'controller_rpm_set_check; ovn_sb_client_load "$SECRETS_FILE"; }' <<<"$B" \
  && pass "compute-add checks the chassis certificate in phase_secrets (before packages)" \
  || fail "compute-add checks the chassis certificate in phase_secrets (before packages)"
U="$(fn cmd_upgrade_run 2>/dev/null)"; [ -n "$U" ] || U="$B"
a="$(grep -n 'ovn_sb_client_load "$SECRETS_FILE"' "$HS" | tail -1 | cut -d: -f1)"
b="$(grep -n 'UPGRADE_STATE=(\[STATE\]="in_progress"' "$HS" | head -1 | cut -d: -f1)"
c="$(grep -n 'upgrade_rabbitmq_transition_precheck$' "$HS" | tail -1 | cut -d: -f1)"
[ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" -lt "$c" ] && [ "$c" -lt "$b" ] \
  && pass "compute upgrade checks the chassis certificate before any state, backup or package change" \
  || fail "compute upgrade checks the chassis certificate before any state, backup or package change" "load=$a precheck=$c state=$b"

# -------------------------------------------------------------- functional
command -v openssl >/dev/null && base64 -w0 </dev/null >/dev/null 2>&1 && [ "${BASH_VERSINFO[0]}" -ge 4 ] || {
  echo "result: $PASS passed, $FAIL failed (functional part needs bash 4+, GNU base64 and openssl)"; exit 2; }
FNS="$(one _ossl; fn ovn_cert_cn; fn ovn_cert_check; fn ovn_cert_warn_expiry; fn ovn_pki_ensure_ca; fn ovn_pki_issue; fn _install_from; one ovn_sb_client_cleanup; one2 _ovn_secret_xtrace_off; one2 _ovn_secret_xtrace_restore; fn ovn_sb_client_load; fn _ovn_sb_client_load; fn _compute_secrets_render; fn cmd_compute_secrets
     fn _operation_lock_proc_start; fn _operation_lock_owner_alive; fn operation_lock_acquire; fn operation_lock_release; fn _operation_exit_cleanup; fn _operation_signal_cleanup)"
for f in ovn_cert_check ovn_pki_ensure_ca ovn_pki_issue ovn_sb_client_load cmd_compute_secrets; do
  grep -q "^$f() {" <<<"$FNS" && pass "$f found in hagistack" || fail "$f found in hagistack"
done
cat > "$T/env.sh" <<EOF
set -Eeuo pipefail
SUDO=""; OS_HOSTNAME=ctrl1; OVN_PKI_DIR="$T/pki"; OVN_SB_CA_DAYS=3650; OVN_SB_CERT_DAYS=730; OVN_SB_RENEW_DAYS=30
OVN_SB_CLIENT_TMP=""; OVN_SB_CHASSIS=""; SECRETS_FILE="$T/ctrl-secrets.env"; COMPUTE_NODE_NAME=""
COMPUTE_SECRET_KEYS="RABBIT_PASS"; declare -A DEPLOY=([ROLE]=controller [RPM_SET_SHA256]=$(printf 'a%.0s' {1..64}))
die(){ echo "die: \$*" >&2; exit 1; }; log_ok(){ echo "ok \$*"; }; log_info(){ echo "info \$*"; }; log_warn(){ echo "warn \$*" >&2; }
_need_privilege(){ :; }; deploy_load(){ :; }; log_error(){ echo "error \$*" >&2; }
HAGISTACK_STATE="$T/state"; OPERATION_LOCK_DIR="$T/state/operation.lock"; OPERATION_LOCK_OWNED=0; OVN_PKI_SCRATCH=""; UPGRADE_ACTIVE=0
# not root: owners are not changed; modes are (they are asserted below)
install(){ local a=(); while [ \$# -gt 0 ]; do case "\$1" in -o|-g) shift 2 ;; *) a+=("\$1"); shift ;; esac; done; command install "\${a[@]}"; }
chown(){ :; }
EOF
printf '%s\n' "$FNS" >> "$T/env.sh"
printf 'RABBIT_PASS=synthetic-test-value\nNOVA_DB_PASS=synthetic-not-for-compute\n' > "$T/ctrl-secrets.env"
run() { OUT="$(bash -c ". '$T/env.sh'; $1" 2>&1)"; RC=$?; }

run 'ovn_pki_ensure_ca'
m1="$(stat -c %a "$T/pki" 2>/dev/null)"; m2="$(stat -c %a "$T/pki/ca.key" 2>/dev/null)"
if [ "$RC" -eq 0 ] && [ "$m1" = 700 ] && [ "$m2" = 600 ] && openssl x509 -in "$T/pki/ca.crt" -noout -text | grep -q 'CA:TRUE, pathlen:0'; then
  pass "CA created: directory 0700, key 0600, CA:TRUE pathlen:0"; else fail "CA created" "rc=$RC dir=$m1 key=$m2 $OUT"; fi
h1="$(sha256sum "$T/pki/ca.crt" "$T/pki/ca.key")"; run 'ovn_pki_ensure_ca'; h2="$(sha256sum "$T/pki/ca.crt" "$T/pki/ca.key")"
[ "$RC" -eq 0 ] && [ "$h1" = "$h2" ] && pass "a second run keeps the CA (idempotent, never replaced)" || fail "a second run keeps the CA" "$OUT"
cp -a "$T/pki" "$T/pki.half"; rm -f "$T/pki.half/ca.crt"
run "OVN_PKI_DIR='$T/pki.half'; ovn_pki_ensure_ca"
[ "$RC" -ne 0 ] && grep -q 'incomplete OVN CA' <<<"$OUT" && [ -s "$T/pki.half/ca.key" ] && [ ! -e "$T/pki.half/ca.crt" ] \
  && pass "a half-present CA stops the run and is left as it is" || fail "a half-present CA stops the run" "rc=$RC $OUT"

run "ovn_pki_issue 192.0.2.10 serverAuth '$T/srv.key' '$T/srv.crt' 192.0.2.10"
[ "$RC" -eq 0 ] && [ "$(stat -c %a "$T/srv.key")" = 600 ] && pass "server certificate issued (key 0600)" || fail "server certificate issued" "$OUT"
run "ovn_cert_check '$T/srv.crt' '$T/pki/ca.crt' sslserver 192.0.2.10 192.0.2.10 '$T/srv.key'"
[ "$RC" -eq 0 ] && pass "server certificate verifies for sslserver, CN, SAN IP and key" || fail "server certificate verifies" "$OUT"
run "ovn_cert_check '$T/srv.crt' '$T/pki/ca.crt' sslclient 192.0.2.10"
[ "$RC" -ne 0 ] && pass "server certificate is refused as a client certificate (EKU)" || fail "server certificate refused as client" "$OUT"
run "ovn_cert_check '$T/srv.crt' '$T/pki/ca.crt' sslserver 192.0.2.10 192.0.2.99"
[ "$RC" -ne 0 ] && grep -q 'no subjectAltName IP 192.0.2.99' <<<"$OUT" && pass "server certificate for another IP is refused" || fail "server certificate for another IP" "$OUT"

run "ovn_pki_issue node1 clientAuth '$T/n1.key' '$T/n1.crt'"
run "ovn_cert_check '$T/n1.crt' '$T/pki/ca.crt' sslclient node1 '' '$T/n1.key'"
[ "$RC" -eq 0 ] && pass "chassis certificate verifies for sslclient, CN and key" || fail "chassis certificate verifies" "$OUT"
run "ovn_cert_check '$T/n1.crt' '$T/pki/ca.crt' sslserver node1"
[ "$RC" -ne 0 ] && pass "chassis certificate is refused as the server certificate (EKU)" || fail "chassis certificate refused as server" "$OUT"
run "ovn_cert_check '$T/n1.crt' '$T/pki/ca.crt' sslclient node2"
[ "$RC" -ne 0 ] && grep -q "for CN 'node1', expected 'node2'" <<<"$OUT" && pass "chassis certificate for another name is refused" || fail "wrong CN refused" "$OUT"
run "ovn_cert_check '$T/n1.crt' '$T/pki/ca.crt' sslclient node1 '' '$T/srv.key'"
[ "$RC" -ne 0 ] && grep -q 'does not belong to certificate' <<<"$OUT" && pass "a key that does not match the certificate is refused" || fail "key mismatch refused" "$OUT"
run "OVN_PKI_DIR='$T/pki2'; ovn_pki_ensure_ca"
run "ovn_cert_check '$T/n1.crt' '$T/pki2/ca.crt' sslclient node1"
[ "$RC" -ne 0 ] && grep -q 'does not verify' <<<"$OUT" && pass "a certificate from another CA is refused" || fail "other CA refused" "$OUT"
# expired chassis certificate signed by the right CA
mkdir -p "$T/ca-db"; : > "$T/ca-db/index"; echo 01 > "$T/ca-db/serial"
cat > "$T/ca.cnf" <<EOF
[ca]
default_ca=x
[x]
dir=$T/ca-db
database=\$dir/index
serial=\$dir/serial
new_certs_dir=\$dir
default_md=sha256
policy=p
unique_subject=no
[p]
commonName=supplied
organizationName=optional
[ext]
basicConstraints=critical,CA:FALSE
extendedKeyUsage=clientAuth
EOF
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$T/old.key" 2>/dev/null
openssl req -new -key "$T/old.key" -subj "/O=hagistack/CN=node1" -out "$T/old.csr"
openssl ca -batch -config "$T/ca.cnf" -cert "$T/pki/ca.crt" -keyfile "$T/pki/ca.key" -in "$T/old.csr" \
  -startdate 20200101000000Z -enddate 20200102000000Z -extensions ext -out "$T/old.crt" >/dev/null 2>&1
run "ovn_cert_check '$T/old.crt' '$T/pki/ca.crt' sslclient node1 '' '$T/old.key'"
[ -s "$T/old.crt" ] && [ "$RC" -ne 0 ] && pass "an expired chassis certificate is refused" || fail "expired certificate refused" "$(ls -l "$T/old.crt" 2>&1) $OUT"

# compute-secrets --node
run 'cmd_compute_secrets'
[ "$RC" -ne 0 ] && grep -q 'needs --node NODE' <<<"$OUT" && pass "compute-secrets without --node is refused" || fail "compute-secrets without --node" "$OUT"
run 'COMPUTE_NODE_NAME="bad;name"; cmd_compute_secrets'
[ "$RC" -ne 0 ] && grep -q 'must be a short host name' <<<"$OUT" && pass "compute-secrets refuses an invalid node name" || fail "invalid node name" "$OUT"
run 'DEPLOY[ROLE]=compute; COMPUTE_NODE_NAME=node1; cmd_compute_secrets'
[ "$RC" -ne 0 ] && grep -q 'runs on the controller' <<<"$OUT" && pass "compute-secrets refuses to run on a compute node" || fail "compute role refused" "$OUT"
ls "$T/pki/issued" > "$T/issued.before"
bash -c ". '$T/env.sh'; COMPUTE_NODE_NAME=node1; cmd_compute_secrets" > "$T/node1.env" 2>"$T/node1.err"; RC=$?
keys="$(grep -oE '^[A-Z0-9_]+=' "$T/node1.env" | tr -d = | sort | tr '\n' ' ')"
if [ "$RC" -eq 0 ] && [ "$keys" = "OVN_SB_CA_CERT_B64 OVN_SB_CHASSIS OVN_SB_CLIENT_CERT_B64 OVN_SB_CLIENT_KEY_B64 RABBIT_PASS RPM_SET_SHA256 " ] \
   && ! grep -q 'PRIVATE KEY' "$T/node1.err"; then
  pass "compute-secrets --node node1 writes the chassis credentials (and no database password) to stdout only"
else fail "compute-secrets --node node1" "rc=$RC keys=$keys $(cat "$T/node1.err")"; fi
new="$(ls "$T/pki/issued" | grep -vxFf "$T/issued.before")"
[ "$(wc -l <<<"$new")" -eq 1 ] && grep -q '^node1\.' <<<"$new" && ! grep -rq 'PRIVATE KEY' "$T/pki/issued" \
  && [ -z "$(ls -A "$T/pki" | grep '^\.node\.')" ] \
  && pass "the issued certificate (never the key) is recorded; no temporary key remains" \
  || fail "issued record" "$new $(ls -A "$T/pki")"

# R3-R2 real-host finding: a reader that stops early (SIGPIPE, `| head`) must
# not leave the scratch directory with the private key; a stale one from an
# earlier crash is removed by the next run.
mkdir -m 0700 "$T/pki/.node.stale1"; : > "$T/pki/.node.stale1/chassis.key"
bash -c ". '$T/env.sh'; COMPUTE_NODE_NAME=node3; cmd_compute_secrets" 2>/dev/null | head -1 >/dev/null
[ -z "$(ls -A "$T/pki" | grep '^\.node\.')" ] \
  && pass "compute-secrets cut short by SIGPIPE leaves no scratch key; a stale scratch directory is removed" \
  || fail "scratch key after SIGPIPE" "$(ls -A "$T/pki")"
CS="$(fn cmd_compute_secrets)"
r="$(grep -nxF '    $SUDO rm -rf "$tdir"; OVN_PKI_SCRATCH=""' <<<"$CS" | head -1 | cut -d: -f1)"
[ -n "$r" ] || r="$(grep -nxF '    $SUDO rm -rf "$tdir"' <<<"$CS" | head -1 | cut -d: -f1)"; w="$(grep -nxF "    printf '%s\\n' \"\$out\"" <<<"$CS" | head -1 | cut -d: -f1)"
[ -n "$r" ] && [ -n "$w" ] && [ "$r" -lt "$w" ] && grep -qF 'out="$(_compute_secrets_render "$tdir")"' <<<"$CS" \
  && pass "compute-secrets removes the scratch key before writing anything" || fail "scratch removed before output" "rm=$r write=$w"

# compute side: ovn_sb_client_load
mkdir -p "$T/n1etc"; cp "$T/node1.env" "$T/n1etc/secrets.env"
run "OS_HOSTNAME=node1; ovn_sb_client_load '$T/n1etc/secrets.env'; echo CHASSIS=\$OVN_SB_CHASSIS; ls \$OVN_SB_CLIENT_TMP; stat -c %a \$OVN_SB_CLIENT_TMP; ovn_sb_client_cleanup; ls -A '$T/n1etc'"
if [ "$RC" -eq 0 ] && grep -q '^CHASSIS=node1$' <<<"$OUT" && grep -q '^700$' <<<"$OUT" && grep -qx 'chassis.key' <<<"$OUT" \
   && [ "$(ls -A "$T/n1etc")" = secrets.env ] && ! grep -q 'PRIVATE KEY' <<<"$OUT"; then
  pass "compute: a valid chassis certificate for this node is accepted (root-only scratch, removed)"
else fail "compute accepts its own certificate" "rc=$RC $OUT"; fi
run "OS_HOSTNAME=node2; ovn_sb_client_load '$T/n1etc/secrets.env'"
[ "$RC" -ne 0 ] && grep -q "certificate for node 'node1', but this node's chassis name is 'node2'" <<<"$OUT" \
  && pass "compute: a certificate for another node is refused" || fail "other node refused" "$OUT"
grep -v '^OVN_SB_CLIENT_KEY_B64=' "$T/node1.env" > "$T/n1etc/secrets.env"
run "OS_HOSTNAME=node1; ovn_sb_client_load '$T/n1etc/secrets.env'"
[ "$RC" -ne 0 ] && grep -q 'has no OVN southbound client certificate' <<<"$OUT" && grep -q 'compute-secrets --node node1' <<<"$OUT" \
  && pass "compute: missing values are refused with the command to regenerate them" || fail "missing values refused" "$OUT"
sed 's/^OVN_SB_CA_CERT_B64=.*/OVN_SB_CA_CERT_B64='"$(base64 -w0 "$T/pki2/ca.crt")"'/' "$T/node1.env" > "$T/n1etc/secrets.env"
run "OS_HOSTNAME=node1; ovn_sb_client_load '$T/n1etc/secrets.env'"
[ "$RC" -ne 0 ] && grep -q 'not usable' <<<"$OUT" && [ "$(ls -A "$T/n1etc")" = secrets.env ] \
  && pass "compute: a certificate that does not chain to the delivered CA is refused (scratch removed)" || fail "wrong CA on compute" "$OUT $(ls -A "$T/n1etc")"
sed 's/^OVN_SB_CLIENT_CERT_B64=.*/OVN_SB_CLIENT_CERT_B64=***not-base64***/' "$T/node1.env" > "$T/n1etc/secrets.env"
run "OS_HOSTNAME=node1; ovn_sb_client_load '$T/n1etc/secrets.env'"
[ "$RC" -ne 0 ] && [ "$(ls -A "$T/n1etc")" = secrets.env ] && pass "compute: corrupt values are refused (scratch removed)" || fail "corrupt values" "$OUT"
sed "s/^OVN_SB_CLIENT_CERT_B64=.*/OVN_SB_CLIENT_CERT_B64=$(base64 -w0 "$T/old.crt")/; s/^OVN_SB_CLIENT_KEY_B64=.*/OVN_SB_CLIENT_KEY_B64=$(base64 -w0 "$T/old.key")/" "$T/node1.env" > "$T/n1etc/secrets.env"
run "OS_HOSTNAME=node1; ovn_sb_client_load '$T/n1etc/secrets.env'"
[ "$RC" -ne 0 ] && grep -q 'not usable' <<<"$OUT" && pass "compute: an expired chassis certificate is refused" || fail "expired on compute" "$OUT"
for f in "$T"/*.err; do :; done
grep -l 'PRIVATE KEY' "$T/node1.err" >/dev/null 2>&1 && fail "no key material on stderr" || pass "no key material on stderr"

# ------------------------------------------------------------------ M-34
# Every external command of these functions runs through $SUDO. A recording
# wrapper writes each command line and its environment to a log (test-only,
# removed with $T); the synthetic key's base64 text must not be in it. The
# log is searched with grep -F -q and never printed.
KEYB64="$(sed -n 's/^OVN_SB_CLIENT_KEY_B64=//p' "$T/node1.env")"
[ -n "$KEYB64" ] || fail "M-34 setup: test key present"
printf '%s' "$KEYB64" > "$T/needle"
cat > "$T/recsudo" <<'EOF'
#!/usr/bin/env bash
{ printf 'ARGV:'; printf ' %q' "$@"; printf '\n'; env | sed 's/^/ENV: /'; } >> "$RECLOG"
exec "$@"
EOF
chmod 0755 "$T/recsudo"
cp "$T/node1.env" "$T/n1etc/secrets.env"
: > "$T/rec.log"
RECLOG="$T/rec.log" bash -c ". '$T/env.sh'; SUDO='$T/recsudo'; OS_HOSTNAME=node1; ovn_sb_client_load '$T/n1etc/secrets.env'; ovn_sb_client_cleanup" >/dev/null 2>"$T/m34.err"; RC=$?
n="$(grep -c '^ARGV:' "$T/rec.log")"
if [ "$RC" -eq 0 ] && [ "$n" -ge 5 ] && ! grep -qF -f "$T/needle" "$T/rec.log"; then
  pass "M-34: compute loader: no command line or environment of the $n commands it runs carries the key"
else fail "M-34: compute loader puts the key on a command line or in the environment" "rc=$RC commands=$n (log not printed)"; fi
: > "$T/rec.log"
RECLOG="$T/rec.log" bash -c ". '$T/env.sh'; SUDO='$T/recsudo'; COMPUTE_NODE_NAME=node4; cmd_compute_secrets" > "$T/node4.env" 2>"$T/m34b.err"; RC=$?
K4="$(sed -n 's/^OVN_SB_CLIENT_KEY_B64=//p' "$T/node4.env")"; printf '%s' "$K4" > "$T/needle4"
n="$(grep -c '^ARGV:' "$T/rec.log")"
if [ "$RC" -eq 0 ] && [ -n "$K4" ] && [ "$n" -ge 5 ] && ! grep -qF -f "$T/needle4" "$T/rec.log" \
   && ! grep -qF -- '-----BEGIN' "$T/rec.log"; then
  pass "M-34: compute-secrets: no command line or environment of the $n commands it runs carries the new key"
else fail "M-34: compute-secrets puts the key on a command line or in the environment" "rc=$RC commands=$n (log not printed)"; fi
# A shell trace (bash -x) must not show the key either.
cp "$T/node1.env" "$T/n1etc/secrets.env"
bash -c ". '$T/env.sh'; OS_HOSTNAME=node1; set -x; ovn_sb_client_load '$T/n1etc/secrets.env'; ovn_sb_client_cleanup; set +x" >/dev/null 2>"$T/m34x.err"; RC=$?
[ "$RC" -eq 0 ] && grep -q '^+' "$T/m34x.err" && ! grep -qF -f "$T/needle" "$T/m34x.err" \
  && pass "M-34: a shell trace (set -x) of the compute loader does not show the key (trace restored afterwards)" \
  || fail "M-34: shell trace shows the key or did not run" "rc=$RC (trace not printed)"
bash -c ". '$T/env.sh'; COMPUTE_NODE_NAME=node5; set -x; cmd_compute_secrets" > "$T/node5.env" 2>"$T/m34y.err"; RC=$?
K5="$(sed -n 's/^OVN_SB_CLIENT_KEY_B64=//p' "$T/node5.env")"; printf '%s' "$K5" > "$T/needle5"
[ "$RC" -eq 0 ] && [ -n "$K5" ] && ! grep -qF -f "$T/needle5" "$T/m34y.err" \
  && pass "M-34: a shell trace of compute-secrets does not show the key" \
  || fail "M-34: shell trace of compute-secrets shows the key" "rc=$RC (trace not printed)"
rm -f "$T"/needle* "$T/rec.log" "$T"/m34*.err "$T/node4.env" "$T/node5.env"

# ------------------------------------------------------------------ M-35
L="$T/state/operation.lock"
[ ! -e "$L" ] && pass "M-35: the earlier runs released the operation lock" || fail "M-35: lock left behind" "$(ls -A "$T/state" 2>&1)"
# A running operation (holding the lock, with its own scratch directory) is
# never disturbed: compute-secrets is refused and removes nothing.
bash -c ". '$T/env.sh'; operation_lock_acquire upgrade; mkdir -m 0700 '$T/pki/.node.live'; : > '$T/pki/.node.live/chassis.key'; : > '$T/held'; sleep 20" >/dev/null 2>&1 &
HOLDER=$!
for i in $(seq 1 50); do [ -e "$T/held" ] && break; sleep 0.1; done
run 'COMPUTE_NODE_NAME=node6; cmd_compute_secrets'
if [ "$RC" -ne 0 ] && grep -q 'another hagistack operation (upgrade) is running' <<<"$OUT" && [ -e "$T/pki/.node.live/chassis.key" ] \
   && ! grep -q 'OVN_SB_CLIENT_KEY_B64' <<<"$OUT"; then
  pass "M-35: while another operation holds the lock, compute-secrets is refused and leaves its scratch directory alone"
else fail "M-35: compute-secrets during a running operation" "rc=$RC $(grep -v B64 <<<"$OUT" | tail -3) live=$(ls -A "$T/pki/.node.live" 2>&1)"; fi
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
rm -rf "$T/pki/.node.live" "$T/held"
# Five parallel runs: each either issues its own node's certificate with the
# matching key, or is refused by the lock; nothing mixed, nothing left.
for nn in pa pb pc pd pe; do
  ( bash -c ". '$T/env.sh'; COMPUTE_NODE_NAME=$nn; cmd_compute_secrets" > "$T/par.$nn.env" 2>"$T/par.$nn.err"; echo $? > "$T/par.$nn.rc" ) &
done
wait
ok=0; refused=0; bad=""
for nn in pa pb pc pd pe; do
  if [ "$(cat "$T/par.$nn.rc")" = 0 ]; then
    mkdir -p "$T/par.$nn"; cp "$T/par.$nn.env" "$T/par.$nn/secrets.env"
    run "OS_HOSTNAME=$nn; ovn_sb_client_load '$T/par.$nn/secrets.env'; ovn_sb_client_cleanup"
    if [ "$RC" -eq 0 ] && grep -qx "OVN_SB_CHASSIS=$nn" "$T/par.$nn.env"; then ok=$((ok+1)); else bad="$bad $nn"; fi
  elif grep -q 'another hagistack operation (compute-secrets) is running\|being initialised' "$T/par.$nn.err" && [ ! -s "$T/par.$nn.env" ]; then
    refused=$((refused+1))
  else bad="$bad $nn(rc=$(cat "$T/par.$nn.rc"))"; fi
done
if [ -z "$bad" ] && [ "$ok" -ge 1 ] && [ $((ok+refused)) -eq 5 ] && [ -z "$(ls -A "$T/pki" | grep '^\.node\.')" ] && [ ! -e "$L" ]; then
  pass "M-35: 5 parallel runs: $ok issued their own node's matching certificate and key, $refused refused by the lock; no scratch key or lock left"
else fail "M-35: parallel runs" "ok=$ok refused=$refused bad=$bad $(ls -A "$T/pki" "$T/state" 2>&1 | tr '\n' ' ')"; fi
rm -rf "$T"/par.*
# F-P4B-1 (P4-B): mutual exclusion under parallel starts. 15 rounds of 8
# simultaneous acquirers; an owner marks ownership with mkdir and checks that
# no other owner exists while it holds the lock. Before the fix a start could
# move another start's half-written lock aside as stale, giving two owners.
dbl=0; okc=0; refc=0; badc=0
for r in $(seq 1 15); do
  for k in 1 2 3 4 5 6 7 8; do
    ( bash -c ". '$T/env.sh'; operation_lock_acquire stress
        if mkdir '$T/own' 2>/dev/null; then sleep 0.05; rmdir '$T/own'; echo OWNED; else echo DOUBLE; fi" > "$T/st.$k.out" 2>"$T/st.$k.err"; echo $? > "$T/st.$k.rc" ) &
  done
  wait
  for k in 1 2 3 4 5 6 7 8; do
    if grep -qx DOUBLE "$T/st.$k.out"; then dbl=$((dbl+1))
    elif grep -qx OWNED "$T/st.$k.out" && [ "$(cat "$T/st.$k.rc")" = 0 ]; then okc=$((okc+1))
    elif grep -q 'another hagistack operation (stress) is running\|being initialised' "$T/st.$k.err"; then refc=$((refc+1))
    else badc=$((badc+1)); fi
  done
  rm -f "$T"/st.*
done
stale="$(ls -A "$T/state" | grep -c '^operation\.lock\.stale' || true)"
if [ "$dbl" -eq 0 ] && [ "$badc" -eq 0 ] && [ "$stale" -eq 0 ] && [ "$okc" -ge 15 ] && [ ! -e "$L" ]; then
  pass "F-P4B-1: 120 parallel starts in 15 rounds: $okc owned alone, $refc refused, 0 double owners, no live lock moved aside"
else fail "F-P4B-1: parallel starts" "owned=$okc refused=$refc double=$dbl other=$badc stale_moves=$stale lock_left=$([ -e "$L" ] && echo yes || echo no)"; fi
rm -rf "$T"/state/operation.lock.stale.*
# P4-B-R1 M-42: release and guard safety.
G="$T/state/lock.guard"
gm="$(stat -c %a "$G" 2>/dev/null)"; [ -f "$G" ] && [ ! -L "$G" ] && [ "$gm" = 644 ] \
  && pass "M-42: the guard is a regular file, mode 0644 (only its owner can write)" || fail "M-42: guard file" "mode=$gm"
# Normal end: the lock is removed and nothing else.
run 'operation_lock_acquire m42; operation_lock_release; [ ! -e "$OPERATION_LOCK_DIR" ] && echo GONE'
[ "$RC" -eq 0 ] && grep -qx GONE <<<"$OUT" && pass "M-42: normal release removes the lock" || fail "M-42: normal release" "rc=$RC $OUT"
# Guard held by someone else for longer than the 10 s release timeout: the
# owner removes nothing and says so; after it ends, the next start recovers
# the lock (dead owner -> moved aside as stale) and owns it.
bash -c ". '$T/env.sh'; operation_lock_acquire m42a; touch '$T/acq'; for i in \$(seq 1 100); do [ -e '$T/gheld' ] && break; sleep 0.05; done; operation_lock_release; [ -d \"\$OPERATION_LOCK_DIR\" ] && echo KEPT; cat \"\$OPERATION_LOCK_DIR/pid\" 2>/dev/null; echo \$\$ > '$T/m42pid'" > "$T/m42.out" 2>"$T/m42.err" & OW=$!
for i in $(seq 1 100); do [ -e "$T/acq" ] && break; sleep 0.05; done
( flock -x "$G" -c 'touch "'"$T"'/gheld"; sleep 13' ) & GH=$!
wait "$OW"; RCO=$?; wait "$GH" 2>/dev/null
op="$(cat "$T/m42pid" 2>/dev/null)"
if [ "$RCO" -eq 0 ] && grep -qx KEPT "$T/m42.out" && grep -qx "$op" "$T/m42.out" && grep -q 'not available; leaving' "$T/m42.err"; then
  pass "M-42: guard not obtainable at release: the owner removes nothing and warns"
else fail "M-42: release without guard" "rc=$RCO out=$(tr '\n' ' ' < "$T/m42.out") err=$(tail -2 "$T/m42.err" | tr '\n' ' ')"; fi
run 'operation_lock_acquire m42b; echo OWNED; operation_lock_release'
if [ "$RC" -eq 0 ] && grep -qx OWNED <<<"$OUT" && grep -q 'moved stale operation lock' <<<"$OUT" && [ ! -e "$L" ]; then
  pass "M-42: the next start recovers that lock (dead owner) and releases cleanly; no permanent lock"
else fail "M-42: recovery after a guard-less release" "rc=$RC $(tail -3 <<<"$OUT" | tr '\n' ' ')"; fi
rm -rf "$T"/state/operation.lock.stale.* "$T"/m42* "$T/gheld" "$T/acq"
# Guard missing at release (removed by someone): same safe outcome.
run 'operation_lock_acquire m42c; rm -f "$HAGISTACK_STATE/lock.guard"; operation_lock_release; [ -d "$OPERATION_LOCK_DIR" ] && echo KEPT'
[ "$RC" -eq 0 ] && grep -qx KEPT <<<"$OUT" && grep -q 'not available; leaving' <<<"$OUT" \
  && pass "M-42: guard missing at release: nothing removed, warning" || fail "M-42: guard missing at release" "rc=$RC $OUT"
run 'operation_lock_acquire m42d; echo OWNED; operation_lock_release; [ ! -e "$OPERATION_LOCK_DIR" ] && echo GONE'
grep -qx OWNED <<<"$OUT" && grep -qx GONE <<<"$OUT" && [ "$(stat -c %a "$G" 2>/dev/null)" = 644 ] \
  && pass "M-42: the next start recreates the guard (0644), recovers and releases" || fail "M-42: recovery after missing guard" "rc=$RC $OUT"
rm -rf "$T"/state/operation.lock.stale.*
# Another process's lock is never removed: a process that believes it owns the
# lock but is not the recorded owner leaves it.
bash -c ". '$T/env.sh'; operation_lock_acquire m42e; touch '$T/held2'; sleep 6" >/dev/null 2>&1 & HO=$!
for i in $(seq 1 60); do [ -e "$T/held2" ] && break; sleep 0.1; done
run 'OPERATION_LOCK_OWNED=1; operation_lock_release; [ -d "$OPERATION_LOCK_DIR" ] && cat "$OPERATION_LOCK_DIR/pid"'
[ "$RC" -eq 0 ] && grep -qx "$HO" <<<"$OUT" && pass "M-42: release by a non-owner leaves the owner's lock in place" || fail "M-42: non-owner release" "rc=$RC holder=$HO $OUT"
wait "$HO" 2>/dev/null; rm -f "$T/held2"
[ ! -e "$L" ] && pass "M-42: the real owner then releases normally" || fail "M-42: owner release after non-owner attempt" "$(ls -A "$T/state")"
# Abnormal end (SIGKILL: no cleanup runs): the next start recovers.
bash -c ". '$T/env.sh'; operation_lock_acquire m42f; touch '$T/held3'; sleep 30" >/dev/null 2>&1 & HK=$!
for i in $(seq 1 60); do [ -e "$T/held3" ] && break; sleep 0.1; done
kill -KILL "$HK"; wait "$HK" 2>/dev/null; rm -f "$T/held3"
run 'operation_lock_acquire m42g; echo OWNED; operation_lock_release'
grep -qx OWNED <<<"$OUT" && grep -q 'moved stale operation lock' <<<"$OUT" && [ ! -e "$L" ] \
  && pass "M-42: after SIGKILL of the owner the next start recovers the lock" || fail "M-42: recovery after SIGKILL" "rc=$RC $(tail -3 <<<"$OUT" | tr '\n' ' ')"
rm -rf "$T"/state/operation.lock.stale.*
# Unsafe guards are refused before anything else happens.
mv "$G" "$G.real"; ln -s "$G.real" "$G"
run 'operation_lock_acquire m42h; echo OWNED'
[ "$RC" -ne 0 ] && grep -q 'is a symbolic link; refusing' <<<"$OUT" && ! grep -qx OWNED <<<"$OUT" && [ ! -e "$L" ] \
  && pass "M-42: a symlinked guard is refused (no lock taken)" || fail "M-42: symlinked guard" "rc=$RC $OUT"
rm -f "$G"; mv "$G.real" "$G"; chmod 0664 "$G"
run 'operation_lock_acquire m42i; echo OWNED'
[ "$RC" -ne 0 ] && grep -q 'writable by group or others' <<<"$OUT" && ! grep -qx OWNED <<<"$OUT" && [ ! -e "$L" ] \
  && pass "M-42: a group-writable guard is refused (no lock taken)" || fail "M-42: group-writable guard" "rc=$RC $OUT"
chmod 0644 "$G"
# SIGPIPE: neither a key nor the lock remains.
bash -c ". '$T/env.sh'; COMPUTE_NODE_NAME=node7; cmd_compute_secrets" 2>/dev/null | head -1 >/dev/null
[ -z "$(ls -A "$T/pki" | grep '^\.node\.')" ] && [ ! -e "$L" ] \
  && pass "M-35: compute-secrets cut short by SIGPIPE leaves neither a scratch key nor the lock" \
  || fail "M-35: SIGPIPE leftovers" "$(ls -A "$T/pki" "$T/state" 2>&1 | tr '\n' ' ')"
# SIGTERM while the key exists in the scratch directory: the exit cleanup
# removes it and releases the lock.
bash -c ". '$T/env.sh'; eval \"\$(declare -f ovn_pki_issue | sed '1s/ovn_pki_issue/_real_issue/')\"
  ovn_pki_issue(){ _real_issue \"\$@\"; : > '$T/issued.flag'; kill -TERM \$\$; sleep 5; }
  COMPUTE_NODE_NAME=node8; cmd_compute_secrets" > "$T/term.out" 2>&1; RC=$?
if [ "$RC" -eq 143 ] && [ -e "$T/issued.flag" ] && [ -z "$(ls -A "$T/pki" | grep '^\.node\.')" ] && [ ! -e "$L" ] \
   && ! grep -q 'B64=' "$T/term.out"; then
  pass "M-35: SIGTERM after the key was written: exit 143, scratch key removed, lock released, nothing printed"
else fail "M-35: SIGTERM cleanup" "rc=$RC flag=$([ -e "$T/issued.flag" ] && echo y) $(ls -A "$T/pki" "$T/state" 2>&1 | tr '\n' ' ')"; fi
rm -f "$T/term.out" "$T/issued.flag"
# Static: the lock is taken before any scratch handling, and every other
# writer of the PKI directory or loader of chassis credentials runs only in
# commands that take the same lock first.
CS="$(fn cmd_compute_secrets)"
l="$(grep -n 'operation_lock_acquire compute-secrets' <<<"$CS" | head -1 | cut -d: -f1)"; f="$(grep -n "name '.node.\*'" <<<"$CS" | head -1 | cut -d: -f1)"
[ -n "$l" ] && [ -n "$f" ] && [ "$l" -lt "$f" ] && pass "M-35: compute-secrets takes the lock before touching scratch directories" \
  || fail "M-35: lock before scratch handling" "lock=$l find=$f"

echo
echo "result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
