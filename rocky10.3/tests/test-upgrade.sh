#!/usr/bin/env bash
# Tests for the hardened explicit upgrade path (P2-R1-A M-06..M-09).
# Runs on Rocky/EL 10 with bash >= 4 and coreutils; it uses synthetic fake
# systemctl/mariadb/df executables and never touches real /etc/hagistack,
# /var/lib/hagistack, services, packages or databases.
#
#   bash rocky10.3/tests/test-upgrade.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
HS="$HERE/../hagistack"
[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "needs bash 4 or later (this is $BASH_VERSION)" >&2; exit 2; }
for t in sha256sum tar mktemp grep sed cut sort comm stat; do
    command -v "$t" >/dev/null || { echo "missing required tool: $t" >&2; exit 2; }
done
T="$(mktemp -d "${TMPDIR:-/tmp}/hs-upgrade-test.XXXXXX")" || exit 2
OUTER_SLEEP=""
cleanup_t(){ [ -n "$OUTER_SLEEP" ] && kill "$OUTER_SLEEP" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup_t EXIT
PASS=0; FAIL=0
pass(){ PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
fail(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2" | head -16; }

OLD="0b61c809ad2e90d5ab07502ae0732aaf61475278b032585cc98d9418c1f62000"
NEW="1111111111111111111111111111111111111111111111111111111111111111"
NEW2="2222222222222222222222222222222222222222222222222222222222222222"
NOW_BOOT="$([ -r /proc/sys/kernel/random/boot_id ] && cat /proc/sys/kernel/random/boot_id || echo test-boot)"

# ------------------------------------------------------------------ fakes
mkdir -p "$T/bin"
cat > "$T/bin/systemctl" <<'SH'
#!/bin/sh
cmd="${1:-}"; [ $# -gt 0 ] && shift
unit=""
for a in "$@"; do case "$a" in -*) ;; *) unit="$a";; esac; done
log="${FAKE_LOG:-/dev/null}"
case "$cmd" in
  is-active)
    if [ -n "${FAKE_SD_DIR:-}" ] && [ -f "$FAKE_SD_DIR/$unit.active" ]; then exit 0; else exit 3; fi ;;
  stop)
    echo "stop $unit" >> "$log"; rm -f "${FAKE_SD_DIR:-/nonexistent}/$unit.active" ;;
  start)
    echo "start $unit" >> "$log"; : > "${FAKE_SD_DIR:-/nonexistent}/$unit.active" ;;
  restart)
    echo "restart $unit" >> "$log"; : > "${FAKE_SD_DIR:-/nonexistent}/$unit.active" ;;
  *)
    echo "$cmd $*" >> "$log" ;;
esac
exit 0
SH
cat > "$T/bin/mariadb" <<'SH'
#!/bin/sh
echo "mariadb $*" >> "${FAKE_LOG:-/dev/null}"
[ "${FAKE_MARIADB_FAIL:-0}" = "1" ] && exit 1
exit 0
SH
cat > "$T/bin/mariadb-dump" <<'SH'
#!/bin/sh
echo "mariadb-dump $*" >> "${FAKE_LOG:-/dev/null}"
[ "${FAKE_BACKUP_FAIL:-0}" = "1" ] && exit 1
[ "${FAKE_BACKUP_EMPTY:-0}" = "1" ] && exit 0
echo "-- synthetic backup for tests"
echo "CREATE DATABASE keystone;"
echo "USE keystone;"
SH
cat > "$T/bin/df" <<'SH'
#!/bin/sh
[ "${FAKE_DF_FAIL:-0}" = "1" ] && exit 1
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
printf 'fake 100000 0 %s 1%% /\n' "${FAKE_DF_AVAIL:-104857600}"
SH
cat > "$T/bin/dnf" <<'SH'
#!/bin/sh
echo "dnf $*" >> "${FAKE_LOG:-/dev/null}"
[ "${FAKE_DNF_FAIL:-0}" = "1" ] && exit 1
exit 0
SH
cat > "$T/bin/rabbitmqctl" <<'SH'
#!/bin/sh
echo "rabbitmqctl $*" >> "${FAKE_LOG:-/dev/null}"
cmd="${1:-}"
case "$cmd" in
  status) exit 0 ;;
  feature_flags|list_feature_flags)
    printf 'Listing feature flags ...\nname\tstate\nclassic_queue_default_version\tenabled\ntransient_nonexcl_queues\tenabled\n'
    exit 0 ;;
  enable_feature_flag) exit 0 ;;
  export_definitions)
    last=""
    for a in "$@"; do last="$a"; done
    [ -n "$last" ] || exit 2
    printf '{"synthetic_definitions":true}\n' > "$last" ;;
  list_users) printf 'guest\n' ;;
  list_vhosts) printf '/\n' ;;
  list_queues) : ;;
  list_exchanges) : ;;
  *) exit 0 ;;
esac
SH
cat > "$T/bin/ovs-vsctl" <<'SH'
#!/bin/sh
exit 0
SH
cat > "$T/bin/rpm" <<'SH'
#!/bin/sh
# No implicit RabbitMQ runtime on the synthetic test host; specific tests may
# define a shell rpm() function when they exercise the runtime precheck.
[ "$1" = "-q" ] && exit 1
if [ -x /usr/bin/rpm ]; then exec /usr/bin/rpm "$@"; fi
exit 1
SH
chmod +x "$T/bin/"*

# run_u <name> <code> [extra env...] -> OUT, RC, state at $T/<name>/{etc,var,sd,log}
run_u() {
    local name="$1" code="$2"; shift 2
    local st="$T/$name"; mkdir -p "$st/etc" "$st/var" "$st/sd" "$st/cwd" "$st/rmqcfg/rabbitmq" "$st/rmqdata/rabbitmq"; : > "$st/log"
    printf 'synthetic rabbitmq config\n' > "$st/rmqcfg/rabbitmq/rabbitmq.conf"
    printf 'synthetic-cookie\n' > "$st/rmqdata/rabbitmq/.erlang.cookie"
    OUT="$(cd "$st/cwd" && env -i PATH="$T/bin:$PATH" HOME="$st" LANG=C \
        HAGISTACK_LIB_ONLY=1 HAGISTACK_ETC="$st/etc" HAGISTACK_STATE="$st/var" NO_COLOR=1 \
        OS_ID=rocky OS_VERSION_ID=10.3 OS_PRETTY="Rocky Linux 10.3" \
        UPGRADE_EXTRA_CONFIG_DIRS= \
        HAGISTACK_TEST_BACKUP_PATHS="$st/etc" \
        HAGISTACK_TEST_RABBITMQ_CONFIG_DIR="$st/rmqcfg/rabbitmq" \
        HAGISTACK_TEST_RABBITMQ_DATA_DIR="$st/rmqdata/rabbitmq" \
        FAKE_SD_DIR="$st/sd" FAKE_LOG="$st/log" TEST_OLD="$OLD" TEST_NEW="$NEW" TEST_NEW2="$NEW2" \
        "$@" bash -c '
            set -euo pipefail
            source "$1"
            SUDO=""
            trap - ERR
            _need_privilege() { :; }
            _preflight_host() { :; }
            phase_compute_preflight() { :; }
            seed_backup() {
                local d="${1:-$UPGRADE_DIR/backup-fixture}"
                $SUDO install -d -m 0700 "$d"
                printf "FROM_SET=%s\nTO_SET=%s\n" "$TEST_OLD" "$TEST_NEW" > "$d/UPGRADE-BACKUP.txt"
                $SUDO tar -cf "$d/config.tar" "$HAGISTACK_ETC"
                printf "CREATE DATABASE keystone;\n" > "$d/openstack-databases.sql"
                printf "{\"synthetic_definitions\":true}\n" > "$d/rabbitmq-definitions.json"
                printf "feature_flags_begin\nend\n" > "$d/rabbitmq-pre-upgrade-state.txt"
                mkdir -p "$d/.rmqcfg/rabbitmq" "$d/.rmqdata/rabbitmq"
                printf "synthetic rabbitmq config\n" > "$d/.rmqcfg/rabbitmq/rabbitmq.conf"
                printf "synthetic-cookie\n" > "$d/.rmqdata/rabbitmq/.erlang.cookie"
                $SUDO tar -cf "$d/rabbitmq-config.tar" -C "$d/.rmqcfg" rabbitmq
                $SUDO tar -cf "$d/rabbitmq-data.tar" -C "$d/.rmqdata" rabbitmq
                printf "synthetic old rpm\n" > "$d/old-rpms.tar"
                rm -rf "$d/.rmqcfg" "$d/.rmqdata"
                ( cd "$d" && sha256sum * > SHA256SUMS )
            }
            seed_state() {  # seed_state <state> <phase> <db_started> <services_stopped> <was_active> [backup_dir]
                local bdir="${6:-}"
                UPGRADE_STATE=([STATE]="$1" [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]="${TEST_ROLE:-all-in-one}" \
                    [BACKUP_DIR]="$bdir" [PHASE]="$2" [DB_STARTED]="$3" [STARTED_AT]="2026-12-18T00:00:00Z" \
                    [UPDATED_AT]="2026-12-18T00:00:00Z" [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" \
                    [SERVICES_STOPPED]="$4" [WAS_ACTIVE]="$5")
                upgrade_state_write
            }
            seed_active() { local u; for u in "$@"; do : > "$FAKE_SD_DIR/$u.active"; done; }
            # Default synthetic runtime for upgrade-flow tests: the pinned final
            # RabbitMQ 4.4.2 / Erlang 29.2 stack. Individual tests override rpm().
            rpm() {
                case "$*" in
                    *"-q --qf"*"rabbitmq-server"*) printf "0:4.4.2-1.el8\tnoarch\n" ;;
                    *"-q --qf"*"erlang-erts"*) return 1 ;;
                    *"-q --qf"*"erlang"*) printf "0:29.2-1.el10\tx86_64\n" ;;
                    *"-qa --qf"*) printf "bash\n" ;;
                    *"-q rabbitmq-server"*) return 0 ;;
                    *) return 1 ;;
                esac
            }
            upgrade_rabbitmq_migrate_runtime() { :; }
            load_stub() {
                DEPLOY=([ROLE]="${TEST_ROLE:-all-in-one}" [MGMT_IP]="192.0.2.10" [REGION_NAME]="RegionOne" \
                    [RPM_SET_SHA256]="$TEST_OLD" [RPM_SET_DIR]="$HAGISTACK_STATE/oldset")
                UPGRADE_ROLE="${TEST_ROLE:-all-in-one}"; UPGRADE_OLD_SET="$TEST_OLD"; UPGRADE_OLD_SET_DIR="$HAGISTACK_STATE/oldset"
            }
            eval "$2"
        ' _ "$HS" "$code" 2>&1)"
    RC=$?
}
check_ok(){ if [ "$RC" -eq 0 ] && { [ -z "${2:-}" ] || grep -qE "$2" <<<"$OUT"; }; then pass "$1"; else fail "$1" "rc=$RC $OUT"; fi; }
check_fail(){ if [ "$RC" -ne 0 ] && grep -qE "$2" <<<"$OUT"; then pass "$1"; else fail "$1" "rc=$RC wanted /$2/: $OUT"; fi; }
state_has(){ local n="$1" re="$2"; local f="$T/$n/var/upgrade/state.env"; if [ -f "$f" ] && grep -qE "$re" "$f"; then pass "$n: state has /$re/"; else fail "$n: state missing /$re/" "$(cat "$f" 2>/dev/null || echo no-state)"; fi; }

echo "== upgrade allowlist / state / lock / ordering tests (fixtures old=${OLD:0:8}…) =="

# 1. Exact transition allowlist
run_u allow1 '
UPGRADE_ALLOWED_TRANSITIONS=""
if upgrade_transition_old_listed "$TEST_OLD"; then echo BAD_EMPTY; else echo EMPTY_OLD_REJECTED; fi
if upgrade_transition_allowed "$TEST_OLD" "$TEST_NEW"; then echo BAD_EMPTY_PAIR; else echo EMPTY_PAIR_REJECTED; fi
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW $TEST_NEW2:$TEST_NEW"
upgrade_transition_old_listed "$TEST_OLD" && echo OLD_LISTED
upgrade_transition_allowed "$TEST_OLD" "$TEST_NEW" && echo PAIR_ALLOWED
if upgrade_transition_allowed "$TEST_OLD" "$TEST_NEW2"; then echo BAD_CROSS; else echo CROSS_REJECTED; fi
if upgrade_transition_old_listed "$TEST_NEW2"; then echo BAD_NEW_AS_OLD; else echo NEW_ONLY_REJECTED; fi
'
check_ok "allowlist: empty list refuses old/new; exact old:new pair accepted, cross pair refused" 'EMPTY_OLD_REJECTED'

# 2. Malformed allowlist fails closed
run_u allow2 '
UPGRADE_ALLOWED_TRANSITIONS="not-a-pair"
upgrade_transition_old_listed "$TEST_OLD" && echo BAD
'
check_fail "allowlist: malformed entry is refused" 'malformed transition'

# 3. State validation: valid/invalid combinations
run_u state_ok '
MODE=val
for spec in "in_progress precheck 0 0" "failed stop_services 0 0" "failed backup 0 1" "failed repos 0 1" "failed packages 0 1" "failed packages_done 0 1" "failed verify 1 1" "failed finalize 1 1"; do
  set -- $spec
  UPGRADE_STATE=([STATE]="$1" [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="$UPGRADE_DIR/backup-x" [PHASE]="$2" [DB_STARTED]="$3" [STARTED_AT]="2026-12-18T00:00:00Z" [UPDATED_AT]="2026-12-18T00:00:00Z" [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]="$4" [WAS_ACTIVE]="httpd+mariadb")
  upgrade_state_validate
done
echo ALL_VALID
'
check_ok "state: valid phase/DB combinations pass validation" ALL_VALID

for bad in \
  "sha|badsha|precheck|0" \
  "dbset|precheck|1|0" \
  "dbmissing|verify|0|1" \
  "role|badrole|precheck|0" \
  "phase|unknownphase|0|0" \
  "bpath|../backup|backup|0" \
  "bmissing|packages|0|1"; do
    name="${bad%%|*}"; rest="${bad#*|}"
    case "$name" in
      sha) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]=bad [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="" [PHASE]=precheck [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=0 [WAS_ACTIVE]=""); upgrade_state_validate' ;;
      dbset) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="" [PHASE]=precheck [DB_STARTED]=1 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=0 [WAS_ACTIVE]=""); upgrade_state_validate' ;;
      dbmissing) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="$UPGRADE_DIR/backup-x" [PHASE]=verify [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=1 [WAS_ACTIVE]="httpd"); upgrade_state_validate' ;;
      role) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=badrole [BACKUP_DIR]="" [PHASE]=precheck [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=0 [WAS_ACTIVE]=""); upgrade_state_validate' ;;
      phase) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="" [PHASE]=unknownphase [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=0 [WAS_ACTIVE]=""); upgrade_state_validate' ;;
      bpath) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]=../backup [PHASE]=backup [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=0 [WAS_ACTIVE]=""); upgrade_state_validate' ;;
      bmissing) code='UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="" [PHASE]=packages [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=1 [WAS_ACTIVE]="httpd"); upgrade_state_validate' ;;
    esac
    run_u "st_$name" "$code"
    check_fail "state: invalid $name is refused" 'corrupt|inconsistent|unsafe|outside|requires|no BACKUP_DIR'
done

# 4. Corrupt/unknown-key state file
run_u state_corrupt '
$SUDO install -d -m 0700 "$UPGRADE_DIR"
printf "STATE=in_progress\nUNKNOWN=x\n" | $SUDO tee "$UPGRADE_STATE_FILE" >/dev/null
upgrade_state_load
'
check_fail "state: unknown key in state file is refused (parse_kv_file fail-closed)" 'unknown key'

# 5. State write/read roundtrip and permissions
run_u state_roundtrip '
UPGRADE_STATE=([STATE]=failed [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=controller [BACKUP_DIR]="$UPGRADE_DIR/backup-x" [PHASE]=packages [DB_STARTED]=0 [STARTED_AT]="2026-12-18T00:00:00Z" [UPDATED_AT]="2026-12-18T00:00:00Z" [FAILED_PHASE]=packages [FAILED_LINE]=10 [FAILED_RC]=1 [SERVICES_STOPPED]=1 [WAS_ACTIVE]="httpd+openstack-glance-api")
upgrade_state_write
[ "$(stat -c %a "$UPGRADE_DIR")" = "700" ] && echo DIR_700
[ "$(stat -c %a "$UPGRADE_STATE_FILE")" = "600" ] && echo FILE_600
UPGRADE_STATE=(); upgrade_state_load
[ "${UPGRADE_STATE[PHASE]}" = "packages" ] && [ "${UPGRADE_STATE[SERVICES_STOPPED]}" = "1" ] && echo ROUNDTRIP
'
check_ok "state: atomic write/read roundtrip with 0700 dir / 0600 file" 'ROUNDTRIP'

# 6. Operation lock: live owner refused, release works
run_u lock_live '
$SUDO install -d -m 0700 "$OPERATION_LOCK_DIR"
printf "%s\n" "$$" > "$OPERATION_LOCK_DIR/pid"
printf "%s\n" "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)" > "$OPERATION_LOCK_DIR/boot_id"
printf "%s\n" "-" > "$OPERATION_LOCK_DIR/starttime"
printf "other-command\n" > "$OPERATION_LOCK_DIR/command"
printf "2026-12-18T00:00:00Z\n" > "$OPERATION_LOCK_DIR/started_at"
operation_lock_acquire upgrade
'
check_fail "lock: a live owner refuses a second upgrade/install" 'another hagistack operation.*is running'

run_u lock_release '
operation_lock_acquire test-command
[ -d "$OPERATION_LOCK_DIR" ] && echo HELD
operation_lock_release
[ ! -e "$OPERATION_LOCK_DIR" ] && echo RELEASED
'
check_ok "lock: acquire then release removes the lock" 'RELEASED'

# 7. Stale lock recovery: dead PID, PID reuse, boot mismatch, old partial lock
run_u lock_stale_dead '
$SUDO install -d -m 0700 "$OPERATION_LOCK_DIR"
printf "9999999\n" > "$OPERATION_LOCK_DIR/pid"; printf "%s\n" "$NOW_BOOT" > "$OPERATION_LOCK_DIR/boot_id"
printf "1\n" > "$OPERATION_LOCK_DIR/starttime"; printf "old\n" > "$OPERATION_LOCK_DIR/command"; printf "2020-01-01T00:00:00Z\n" > "$OPERATION_LOCK_DIR/started_at"
operation_lock_acquire upgrade
[ -f "$OPERATION_LOCK_DIR/pid" ] && echo ACQUIRED
ls -d "$OPERATION_LOCK_DIR".stale.* >/dev/null 2>&1 && echo STALE_MOVED
' NOW_BOOT="$NOW_BOOT"
check_ok "lock: dead-PID stale lock is safely moved aside and acquired" 'STALE_MOVED'

run_u lock_pid_reuse '
$SUDO install -d -m 0700 "$OPERATION_LOCK_DIR"
printf "%s\n" "$$" > "$OPERATION_LOCK_DIR/pid"
printf "%s\n" "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)" > "$OPERATION_LOCK_DIR/boot_id"
printf "1\n" > "$OPERATION_LOCK_DIR/starttime"
printf "other-command\n" > "$OPERATION_LOCK_DIR/command"; printf "2026-12-18T00:00:00Z\n" > "$OPERATION_LOCK_DIR/started_at"
operation_lock_acquire upgrade
ls -d "$OPERATION_LOCK_DIR".stale.* >/dev/null 2>&1 && echo PID_REUSE_STALE_MOVED
'
check_ok "lock: same live PID with different /proc starttime (PID reuse) is treated as stale" 'PID_REUSE_STALE_MOVED'

run_u lock_boot_mismatch '
$SUDO install -d -m 0700 "$OPERATION_LOCK_DIR"
printf "%s\n" "$$" > "$OPERATION_LOCK_DIR/pid"
printf "old-boot-id\n" > "$OPERATION_LOCK_DIR/boot_id"
printf "%s\n" "-" > "$OPERATION_LOCK_DIR/starttime"
printf "other-command\n" > "$OPERATION_LOCK_DIR/command"; printf "2026-12-18T00:00:00Z\n" > "$OPERATION_LOCK_DIR/started_at"
operation_lock_acquire upgrade
ls -d "$OPERATION_LOCK_DIR".stale.* >/dev/null 2>&1 && echo BOOT_STALE_MOVED
'
check_ok "lock: recorded boot id mismatch is treated as stale" 'BOOT_STALE_MOVED'

run_u lock_partial_old '
$SUDO install -d -m 0700 "$OPERATION_LOCK_DIR"
touch -d "60 seconds ago" "$OPERATION_LOCK_DIR"
operation_lock_acquire upgrade
[ -f "$OPERATION_LOCK_DIR/pid" ] && echo PARTIAL_OLD_RECOVERED
'
check_ok "lock: old lock directory without owner files is recovered" 'PARTIAL_OLD_RECOVERED'

run_u lock_partial_fresh '
$SUDO install -d -m 0700 "$OPERATION_LOCK_DIR"
operation_lock_acquire upgrade
'
check_fail "lock: freshly-created ownerless lock is not raced" 'being initialised'

# 8. Normal command conflict with active lock / unfinished upgrade state
run_u conflict_upgrade_state '
$SUDO install -d -m 0700 "$UPGRADE_DIR"
printf "STATE=failed\n" > "$UPGRADE_STATE_FILE"
_operation_check_no_upgrade_state
'
check_fail "conflict: normal command refuses an unfinished upgrade state" 'unfinished or unarchived upgrade state'

# Create a live lock owned by a sleep process in the outer shell, then run cmd_all_in_one.
sleep 30 &
OUTER_SLEEP=$!
st="$T/conflict_install_lock"; mkdir -p "$st/etc" "$st/var" "$st/sd" "$st/cwd" "$st/var/lock"; : > "$st/log"
printf '%s\n' "$OUTER_SLEEP" > "$st/var/lock/pid"
if [ -r /proc/sys/kernel/random/boot_id ]; then cp /proc/sys/kernel/random/boot_id "$st/var/lock/boot_id"; else echo test-boot > "$st/var/lock/boot_id"; fi
printf '%s\n' "-" > "$st/var/lock/starttime"
printf 'other-upgrade\n' > "$st/var/lock/command"; printf '2026-12-18T00:00:00Z\n' > "$st/var/lock/started_at"
OUT="$(cd "$st/cwd" && env -i PATH="$T/bin:$PATH" HOME="$st" HAGISTACK_LIB_ONLY=1 HAGISTACK_ETC="$st/etc" HAGISTACK_STATE="$st/var" NO_COLOR=1 FAKE_SD_DIR="$st/sd" FAKE_LOG="$st/log" TEST_OLD="$OLD" TEST_NEW="$NEW" bash -c '
 set -Eeuo pipefail; source "$1"; SUDO=""; trap - ERR; _need_privilege(){ :; }; _preflight_host(){ :; }
 phase_preflight(){ echo PREFLIGHT_CALLED; }
 cmd_all_in_one' _ "$HS" 2>&1)"; RC=$?
check_fail "install/upgrade conflict: cmd_all_in_one refuses while another operation holds the lock" 'another hagistack operation'
if ! grep -q 'PREFLIGHT_CALLED' <<<"$OUT"; then pass "install/upgrade conflict: no preflight/state/cache action before lock"; else fail "install/upgrade conflict: preflight ran before lock" "$OUT"; fi
if ! compgen -G "$st/var/lock.stale.*" >/dev/null && [ ! -e "$st/var/upgrade/state.env" ]; then pass "install/upgrade conflict: no state created and live lock not disturbed"; else fail "install/upgrade conflict: state or live lock disturbed"; fi

run_u check_bypasses_lock '
_operation_lock_owner_alive() { return 0; }
phase_preflight() { echo PREFLIGHT_CALLED; }
print_resolved_config() { echo CONFIG_PRINTED; }
CHECK_ONLY=1
cmd_all_in_one
[ ! -e "$OPERATION_LOCK_DIR" ] && echo NO_LOCK_CREATED
'
check_ok "dry-run: --check reads/plans without taking the lock" 'NO_LOCK_CREATED'

# 9. --check / dry-run must not create lock/state or prepare target set
run_u dryrun '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
CHECK_ONLY=1; RPM_SOURCE=build; UPGRADE_TO_RPM_SET="$TEST_NEW"
upgrade_load_record() { UPGRADE_ROLE=all-in-one; UPGRADE_OLD_SET="$TEST_OLD"; UPGRADE_OLD_SET_DIR="/tmp/old"; echo LOAD_RECORD; }
phase_rpm_source() { echo PREPARED_TARGET; RPM_SET_SHA256="$TEST_NEW"; }
cmd_upgrade
[ ! -e "$OPERATION_LOCK_DIR" ] && echo NO_LOCK
[ ! -e "$UPGRADE_STATE_FILE" ] && echo NO_STATE
'
check_ok "dry-run: --check validates/prints plan without lock, state, download/build" 'no lock or state file was created'

# 10. cmd_upgrade takes lock before upgrade_run_locked and releases at exit
run_u cmdu_lockorder '
operation_lock_acquire_orig_check=0
upgrade_run_locked() { [ -d "$OPERATION_LOCK_DIR" ] && [ "$(cat "$OPERATION_LOCK_DIR/pid")" = "$$" ] && echo RUN_LOCKED; }
upgrade_load_record() { :; }
cmd_upgrade
echo AFTER_RUN
'
check_ok "upgrade: operation lock is held before upgrade_run_locked" 'RUN_LOCKED'

# 11. Lock acquired then deployment revalidated (load record stub sees lock)
run_u cmdu_revalidate '
operation_lock_acquire() { mkdir -p "$OPERATION_LOCK_DIR"; printf "%s\n" "$$" > "$OPERATION_LOCK_DIR/pid"; OPERATION_LOCK_OWNED=1; echo LOCK_ACQUIRED; }
upgrade_run_locked() { upgrade_load_record; echo RUN_LOCKED; }
upgrade_load_record() { [ -d "$OPERATION_LOCK_DIR" ] && echo REVALIDATED_UNDER_LOCK; }
cmd_upgrade
'
check_ok "upgrade: deployment/state validation occurs after lock acquisition" 'REVALIDATED_UNDER_LOCK'

# 12. Service unit sets: control plane and RabbitMQ are stopped; data plane/DB/cache stay running
run_u units '
UPGRADE_CONTROLLED_ALL="$(upgrade_controlled_units all-in-one)"
UPGRADE_CONTROLLED_CTRL="$(upgrade_controlled_units controller)"
UPGRADE_CONTROLLED_COMP="$(upgrade_controlled_units compute)"
case " $UPGRADE_CONTROLLED_ALL " in *" openvswitch "*|*" ovn-controller "*|*" ovn-northd "*|*" virtqemud "*|*" mariadb "*|*" memcached "*) echo BAD_DATA_PLANE_STOP;; *) echo DATA_PLANE_NOT_STOPPED;; esac
case " $UPGRADE_CONTROLLED_ALL " in *" rabbitmq-server "*|*" httpd "*|*" openstack-nova-compute "*|*" openstack-nova-conductor "*) echo ALL_CONTROLLED;; *) echo BAD_ALL;; esac
case " $UPGRADE_CONTROLLED_CTRL " in *" openstack-nova-compute "*) echo BAD_CTRL;; *) echo CTRL_NO_COMPUTE;; esac
case " $UPGRADE_CONTROLLED_CTRL " in *" rabbitmq-server "*) echo CTRL_QUEUE_STOPPED;; *) echo BAD_CTRL_QUEUE;; esac
case " $UPGRADE_CONTROLLED_COMP " in *" openstack-nova-compute "*|*" neutron-ovn-metadata-agent "*) echo COMPUTE_CONTROLLED;; *) echo BAD_COMP;; esac
case " $UPGRADE_CONTROLLED_COMP " in *" httpd "*|*" openvswitch "*|*" ovn-controller "*|*" rabbitmq-server "*|*" openstack-nova-conductor "*) echo BAD_COMP_STOP;; *) echo COMPUTE_KEEPS_PLANE;; esac
case " $(upgrade_health_units compute) " in *" openvswitch "*|*" ovn-controller "*) echo HEALTH_PLANE;; *) echo BAD_HEALTH;; esac
'
check_ok "services: control plane is stopped and OVS/OVN/libvirt/DB/cache stay running" '^DATA_PLANE_NOT_STOPPED$'
check_ok "services: controller stops RabbitMQ" '^CTRL_QUEUE_STOPPED$'

# 13. Full happy path ordering + backup before packages + state/deployment last
run_u flow_ok '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; CHECK_ONLY=0
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\nRPM_SET_SHA256=%s\n" "$TEST_OLD" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active httpd openstack-nova-compute openstack-nova-conductor neutron-ovn-metadata-agent openvswitch ovn-controller ovn-northd mariadb rabbitmq-server memcached virtqemud
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
phase_repos() { echo "phase_repos" >> "$FAKE_LOG"; service_active httpd && echo UNIT_ACTIVE_REPOS >> "$FAKE_LOG"; service_active openstack-nova-compute && echo UNIT_ACTIVE_REPOS >> "$FAKE_LOG"; return 0; }
upgrade_install_packages() { echo "phase_packages" >> "$FAKE_LOG"; service_active httpd && echo UNIT_ACTIVE_PACKAGES >> "$FAKE_LOG"; service_active openstack-nova-compute && echo UNIT_ACTIVE_PACKAGES >> "$FAKE_LOG"; return 0; }
upgrade_rabbitmq_migrate_runtime() { echo "phase_rabbitmq_migrate" >> "$FAKE_LOG"; return 0; }
upgrade_rabbitmq_enable_flags_after_backup() { echo "phase_rabbitmq_flags_after_backup" >> "$FAKE_LOG"; return 0; }
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
upgrade_start_services() { echo "phase_start" >> "$FAKE_LOG"; }
upgrade_verify_health() { echo "phase_health" >> "$FAKE_LOG"; }
deploy_set() { echo "deploy_set $*" >> "$FAKE_LOG"; [ "$1" = "RPM_SOURCE" ] && ! grep -q "phase_health" "$FAKE_LOG" && echo DEPLOY_BEFORE_HEALTH >> "$FAKE_LOG"; printf "%s=%s\n" "$1" "$2" > "$HAGISTACK_ETC/deployment.env"; }
UPGRADE_ACTIVE=0
UPGRADE_STATE=()
upgrade_run_locked
echo RAN_OK
'
check_ok "flow: full upgrade succeeds with fake system services" 'RAN_OK'
if f="$T/flow_ok/log"; then
  if grep -q '^mariadb-dump' "$f" && grep -q '^stop httpd$' "$f" && grep -q '^phase_repos$' "$f" && grep -q '^phase_packages$' "$f" && grep -q '^phase_config$' "$f"; then
    a=$(grep -n '^stop httpd$' "$f" | head -1 | cut -d: -f1)
    b=$(grep -n '^mariadb-dump' "$f" | head -1 | cut -d: -f1)
    c=$(grep -n '^phase_repos$' "$f" | head -1 | cut -d: -f1)
    d=$(grep -n '^phase_packages$' "$f" | head -1 | cut -d: -f1)
    e=$(grep -n '^phase_config$' "$f" | head -1 | cut -d: -f1)
    f1=$(grep -n '^phase_rabbitmq_flags_after_backup$' "$f" | head -1 | cut -d: -f1)
    if [ "$a" -lt "$b" ] && [ "$b" -lt "$f1" ] && [ "$f1" -lt "$c" ] && [ "$c" -lt "$d" ] && [ "$d" -lt "$e" ]; then pass "order: stop services -> consistent backup -> RabbitMQ flags after backup -> repos -> dnf -> DB/config phases"; else fail "order: unexpected line order" "a=$a b=$b f=$f1 c=$c d=$d e=$e $(cat "$f")"; fi
  else fail "order: expected log lines missing" "$(cat "$f")"; fi
  if grep -q 'UNIT_ACTIVE_REPOS\|UNIT_ACTIVE_PACKAGES' "$f"; then fail "order: controlled services active during backup/packages"; else pass "order: controlled services inactive during repos/package update"; fi
  if grep -qE '^stop (openvswitch|ovn-controller|ovn-northd|virtqemud|mariadb|memcached)$' "$f"; then fail "order: data plane/DB/cache was stopped"; else pass "order: OVS/OVN/libvirt/MariaDB/memcached stayed running"; fi
  if grep -q '^stop rabbitmq-server$' "$f"; then pass "order: RabbitMQ stopped before the consistent backup"; else fail "order: RabbitMQ was not stopped before backup"; fi
  if grep -q '^DEPLOY_BEFORE_HEALTH' "$f"; then fail "order: deployment.env written before health"; else pass "order: deployment.env not updated before health checks"; fi
fi
if ls "$T/flow_ok/var/upgrade"/state.complete.* >/dev/null 2>&1 && [ ! -e "$T/flow_ok/var/upgrade/state.env" ]; then pass "flow: state archived as complete after success"; else fail "flow: state not archived" "$(ls -la "$T/flow_ok/var/upgrade" 2>/dev/null)"; fi
if [ -d "$T/flow_ok/var/oldset" ]; then pass "flow: old RPM set directory retained"; else fail "flow: old RPM set removed"; fi

# 14. Backup failure: dnf/repos never run; services restored
run_u backup_fail '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; CHECK_ONLY=0
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active httpd openstack-nova-compute openstack-nova-conductor
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
phase_repos() { echo "phase_repos" >> "$FAKE_LOG"; }
upgrade_install_packages() { echo "phase_packages" >> "$FAKE_LOG"; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
trap "_on_err \$LINENO" ERR
upgrade_run_locked
echo SHOULD_NOT_REACH
' FAKE_BACKUP_FAIL=1
check_fail "failure: dnf/repos are not run when the backup fails" 'database backup failed'
f="$T/backup_fail/log"
if grep -q 'phase_repos\|phase_packages' "$f"; then fail "failure: repo/package phase ran after failed backup"; else pass "failure: no repo/package phase after failed backup"; fi
if grep -q '^start httpd$' "$f" && grep -q '^start openstack-nova-compute$' "$f"; then pass "failure: originally active services restored after backup failure"; else fail "failure: services not restored after backup failure" "$(cat "$f")"; fi
if [ -f "$T/backup_fail/var/upgrade/state.env" ] && grep -q '^STATE=failed$' "$T/backup_fail/var/upgrade/state.env" && grep -q '^DB_STARTED=0$' "$T/backup_fail/var/upgrade/state.env"; then pass "failure: failed backup state records DB_STARTED=0"; else fail "failure: failed backup state missing" "$(cat "$T/backup_fail/var/upgrade/state.env" 2>/dev/null)"; fi

# 15. Insufficient disk: no service stopped, no backup, no package step
run_u disk_fail '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; CHECK_ONLY=0
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active httpd openstack-nova-compute
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
phase_repos() { echo "phase_repos" >> "$FAKE_LOG"; }
upgrade_install_packages() { echo "phase_packages" >> "$FAKE_LOG"; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
trap "_on_err \$LINENO" ERR
upgrade_run_locked
echo SHOULD_NOT_REACH
' FAKE_DF_AVAIL=1024
check_fail "failure: insufficient disk space refuses before stopping services" 'only [0-9]+ KiB free'
f="$T/disk_fail/log"
if grep -q '^stop \|^start \|^mariadb-dump\|^phase_repos\|^phase_packages' "$f"; then fail "failure: action happened despite low disk" "$(cat "$f")"; else pass "failure: no stop/backup/package action on insufficient disk"; fi

# 16. Backup integrity verification detects corruption
run_u backup_verify_bad '
seed_backup "$UPGRADE_DIR/backup-x"
printf "tampered\n" >> "$UPGRADE_DIR/backup-x/openstack-databases.sql"
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
'
check_fail "backup: corrupted file fails SHA-256 verification" 'SHA256SUMS verification failed'

run_u backup_verify_missing_db '
mkdir -p "$HAGISTACK_ETC"
printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
seed_backup "$UPGRADE_DIR/backup-x"
rm -f "$UPGRADE_DIR/backup-x/openstack-databases.sql"
( cd "$UPGRADE_DIR/backup-x" && rm -f SHA256SUMS && sha256sum UPGRADE-BACKUP.txt config.tar > SHA256SUMS )
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
'
check_fail "backup: missing database dump is refused" 'missing or empty'

# 17. RPM scriptlet service state change detected/stopped, DB not started
run_u scriptlet '
DEPLOY=([ROLE]=all-in-one)
seed_active httpd openstack-nova-compute
UPGRADE_STATE=([STATE]=in_progress [FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one [BACKUP_DIR]="" [PHASE]=packages [DB_STARTED]=0 [STARTED_AT]=x [UPDATED_AT]=x [FAILED_PHASE]="" [FAILED_LINE]="" [FAILED_RC]="" [SERVICES_STOPPED]=1 [WAS_ACTIVE]="httpd+openstack-nova-compute")
upgrade_verify_services_stopped
'
check_fail "scriptlet: a service started by RPM scriptlet is detected, stopped and refused" 'changed controlled service state during dnf'
if grep -q '^stop httpd$' "$T/scriptlet/log"; then pass "scriptlet: unit restarted by scriptlet was stopped again"; else fail "scriptlet: unit not stopped" "$(cat "$T/scriptlet/log")"; fi

# 18. Abnormal exit during dnf: state failed phase packages, DB_STARTED=0, no restore
run_u dnf_fail '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; CHECK_ONLY=0
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active httpd openstack-nova-compute
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
phase_repos() { echo "phase_repos" >> "$FAKE_LOG"; }
upgrade_install_packages() { echo "phase_packages" >> "$FAKE_LOG"; return 1; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
trap "_on_err \$LINENO" ERR
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "failure: abnormal exit during package update is recorded" 'aborted at line|dnf upgrade failed|Nothing is rolled back'
state_has dnf_fail '^STATE=failed$'
state_has dnf_fail '^PHASE=packages$'
state_has dnf_fail '^DB_STARTED=0$'
if awk '/^phase_packages$/{seen=1} seen && /^start /{found=1} END{exit !found}' "$T/dnf_fail/log"; then fail "failure: services restarted automatically after possible package change"; else pass "failure: services remain stopped after package-phase failure"; fi
if grep -q '^phase_config$' "$T/dnf_fail/log"; then fail "failure: config phase ran after package failure"; else pass "failure: no DB/config phase after package failure"; fi

# 19. State file corruption values
run_u state_bad_value '
$SUDO install -d -m 0700 "$UPGRADE_DIR"
printf "STATE=failed\nFROM_SET=bad\nTO_SET=%s\nROLE=all-in-one\nBACKUP_DIR=\nPHASE=precheck\nDB_STARTED=0\nSTARTED_AT=x\nUPDATED_AT=x\nFAILED_PHASE=\nFAILED_LINE=\nFAILED_RC=\nSERVICES_STOPPED=0\nWAS_ACTIVE=\n" "$TEST_NEW" > "$UPGRADE_STATE_FILE"
upgrade_state_load
'
check_fail "state: corrupt FROM_SET value is refused" 'corrupt: FROM_SET'

# 20. Resume refused after DB_STARTED=1 (and target preparation not called)
run_u resume_after_db '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; UPGRADE_RESUME=1
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { echo PREPARE_CALLED; RPM_SET_SHA256="$TEST_NEW"; }
seed_backup "$UPGRADE_DIR/backup-x"
seed_state failed config 1 1 "httpd" "$UPGRADE_DIR/backup-x"
upgrade_run_locked
'
check_fail "resume: automatic resume after DB_STARTED=1 is refused" 'database/configuration phases had started.*automatic resume is refused'
if grep -q PREPARE_CALLED <<<"$OUT"; then fail "resume: target preparation ran before state refusal"; else pass "resume: no target preparation before refusing DB_STARTED=1"; fi
state_has resume_after_db '^DB_STARTED=1$'

# 21. Resume allowed before DB migration (packages_done DB_STARTED=0)
run_u resume_before_db '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; UPGRADE_RESUME=1
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
seed_backup "$UPGRADE_DIR/backup-x"
seed_state failed packages_done 0 1 "httpd" "$UPGRADE_DIR/backup-x"
upgrade_verify_installed_packages() { echo "phase_verify_installed" >> "$FAKE_LOG"; }
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
upgrade_start_services() { echo "phase_start" >> "$FAKE_LOG"; }
upgrade_verify_health() { echo "phase_health" >> "$FAKE_LOG"; }
deploy_set() { echo "deploy_set $*" >> "$FAKE_LOG"; }
UPGRADE_ACTIVE=0; UPGRADE_STATE=()
upgrade_run_locked
echo RESUMED_OK
'
check_ok "resume: packages_done with DB_STARTED=0 resumes after verifying backup" 'RESUMED_OK'
if grep -q '^phase_config$' "$T/resume_before_db/log"; then pass "resume: config phase ran after allowed resume"; else fail "resume: config phase missing" "$(cat "$T/resume_before_db/log")"; fi

# 21b. Resume from phase=repos reruns phase_repos before packages
run_u resume_repos '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; UPGRADE_RESUME=1
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
phase_repos() { echo "phase_repos" >> "$FAKE_LOG"; }
upgrade_install_packages() { echo "phase_packages" >> "$FAKE_LOG"; }
upgrade_verify_installed_packages() { echo "phase_verify_installed" >> "$FAKE_LOG"; }
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
upgrade_start_services() { echo "phase_start" >> "$FAKE_LOG"; }
upgrade_verify_health() { echo "phase_health" >> "$FAKE_LOG"; }
deploy_set() { echo "deploy_set $*" >> "$FAKE_LOG"; }
seed_backup "$UPGRADE_DIR/backup-x"
seed_state failed repos 0 1 "httpd" "$UPGRADE_DIR/backup-x"
UPGRADE_ACTIVE=0; UPGRADE_STATE=()
upgrade_run_locked
echo REPOS_RESUMED
'
check_ok "resume: phase=repos with DB_STARTED=0 reruns repos before packages and completes" 'REPOS_RESUMED'
if grep -q '^phase_repos$' "$T/resume_repos/log" && grep -q '^phase_packages$' "$T/resume_repos/log"; then
    r=$(grep -n '^phase_repos$' "$T/resume_repos/log" | head -1 | cut -d: -f1)
    p=$(grep -n '^phase_packages$' "$T/resume_repos/log" | head -1 | cut -d: -f1)
    if [ "$r" -lt "$p" ]; then pass "resume: repos phase reran before package phase"; else fail "resume: repos not before packages"; fi
else fail "resume: repos/package phases missing" "$(cat "$T/resume_repos/log")"; fi

# 22. Failure immediately before DB migration (packages_done DB_STARTED=0, backup invalid -> refused before DB)
run_u resume_backup_bad '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; UPGRADE_RESUME=1
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; }
seed_backup "$UPGRADE_DIR/backup-x"
printf "tampered\n" >> "$UPGRADE_DIR/backup-x/config.tar"
seed_state failed packages_done 0 1 "httpd" "$UPGRADE_DIR/backup-x"
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
UPGRADE_ACTIVE=0; UPGRADE_STATE=()
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "resume: corrupt backup is refused before DB/config phases" 'backup integrity verification failed before resume'

# 23. Health check failure after DB started: state failed verify, no finalize
run_u health_fail '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; UPGRADE_RESUME=1
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; }
seed_backup "$UPGRADE_DIR/backup-x"
seed_state failed packages_done 0 1 "httpd" "$UPGRADE_DIR/backup-x"
upgrade_verify_installed_packages() { :; }
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
upgrade_start_services() { echo "phase_start" >> "$FAKE_LOG"; }
upgrade_verify_health() { echo "phase_health" >> "$FAKE_LOG"; return 1; }
deploy_set() { echo "deploy_set $*" >> "$FAKE_LOG"; }
UPGRADE_ACTIVE=0; UPGRADE_STATE=()
trap "_on_err \$LINENO" ERR
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "health: health-check failure stops upgrade" 'aborted at line|failed'
state_has health_fail '^STATE=failed$'
state_has health_fail '^PHASE=verify$'
state_has health_fail '^DB_STARTED=1$'
if grep -q '^deploy_set' "$T/health_fail/log"; then fail "health: deployment.env updated despite failed health"; else pass "health: deployment.env not updated after failed health check"; fi
if [ -e "$T/health_fail/var/upgrade/state.env" ]; then pass "health: failed state preserved (not archived)"; else fail "health: failed state missing"; fi

# 24. deployment.env update failure: failed finalize, DB_STARTED=1, no archive
run_u deploy_fail '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; UPGRADE_RESUME=1
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\nORIGINAL=1\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; }
seed_backup "$UPGRADE_DIR/backup-x"
seed_state failed packages_done 0 1 "httpd" "$UPGRADE_DIR/backup-x"
upgrade_verify_installed_packages() { :; }
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
upgrade_start_services() { echo "phase_start" >> "$FAKE_LOG"; }
upgrade_verify_health() { echo "phase_health" >> "$FAKE_LOG"; }
deploy_set() { echo "deploy_set_fail $*" >> "$FAKE_LOG"; return 1; }
UPGRADE_ACTIVE=0; UPGRADE_STATE=()
trap "_on_err \$LINENO" ERR
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "finalize: deployment.env update failure is recorded, not reported success" 'aborted at line|deploy_set_fail|failed'
state_has deploy_fail '^STATE=failed$'
state_has deploy_fail '^PHASE=finalize$'
state_has deploy_fail '^DB_STARTED=1$'
if grep -q '^ORIGINAL=1$' "$T/deploy_fail/etc/deployment.env" && ! grep -q '^STATE=complete$' "$T/deploy_fail/var/upgrade/state.env"; then pass "finalize: deployment record unchanged and state not complete after update failure"; else fail "finalize: deployment/state changed unexpectedly"; fi

# 25. Compute upgrade requires controller's target set identity
run_u compute_mismatch '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; TEST_ROLE=compute
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=compute\n" > "$HAGISTACK_ETC/deployment.env"
printf "RPM_SET_SHA256=%s\n" "$TEST_NEW2" > "$HAGISTACK_ETC/secrets.env"
mkdir -p "$HAGISTACK_STATE/oldset"
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "compute: upgrade refuses a target set different from the controller's" 'controller RPM set.*differs from prepared set'
if [ ! -e "$T/compute_mismatch/var/upgrade/state.env" ]; then pass "compute: mismatch refused before creating upgrade state"; else fail "compute: state created despite mismatch"; fi

# 26. Compute upgrade with matching controller identity + preflight/health path
run_u compute_ok '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; TEST_ROLE=compute
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=compute\n" > "$HAGISTACK_ETC/deployment.env"
printf "RPM_SET_SHA256=%s\n" "$TEST_NEW" > "$HAGISTACK_ETC/secrets.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active openstack-nova-compute neutron-ovn-metadata-agent openvswitch ovn-controller virtqemud
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; echo "phase_rpm_source" >> "$FAKE_LOG"; }
phase_repos() { echo "phase_repos" >> "$FAKE_LOG"; }
upgrade_install_packages() { echo "phase_packages" >> "$FAKE_LOG"; }
upgrade_apply_config() { echo "phase_config" >> "$FAKE_LOG"; }
upgrade_start_services() { echo "phase_start" >> "$FAKE_LOG"; }
upgrade_verify_health() { echo "phase_health" >> "$FAKE_LOG"; }
deploy_set() { echo "deploy_set $*" >> "$FAKE_LOG"; }
# R3-R2: the chassis certificate itself is tested in test-r3r2-sb-tls.sh
ovn_sb_client_load() { echo "sb_client_load $1" >> "$FAKE_LOG"; }
ovn_sb_client_cleanup() { :; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
upgrade_run_locked
echo COMPUTE_OK
'
check_ok "compute: matching controller target set proceeds" 'COMPUTE_OK'
grep -q "^sb_client_load .*secrets.env$" "$T/compute_ok/log" && pass "R3-R2 compute: upgrade validates the chassis certificate from secrets.env" || fail "R3-R2 compute: chassis certificate not validated" "$(cat "$T/compute_ok/log")"

# R3-R2: a compute node whose secrets file has no chassis certificate is
# refused before any upgrade state exists (old compute-secrets file).
run_u compute_nocert '
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; TEST_ROLE=compute
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=compute\n" > "$HAGISTACK_ETC/deployment.env"
printf "RPM_SET_SHA256=%s\n" "$TEST_NEW" > "$HAGISTACK_ETC/secrets.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active openstack-nova-compute neutron-ovn-metadata-agent openvswitch ovn-controller virtqemud
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "R3-R2 compute: upgrade with an old secrets file (no chassis certificate) is refused" 'no OVN southbound client certificate for this node'
if [ ! -e "$T/compute_nocert/var/upgrade/state.env" ]; then pass "R3-R2 compute: refused before creating upgrade state"; else fail "R3-R2 compute: state created without a certificate"; fi
if ! grep -qE '^stop (openvswitch|ovn-controller|virtqemud)$' "$T/compute_ok/log"; then pass "compute: data plane/libvirt not stopped"; else fail "compute: data plane stopped" "$(cat "$T/compute_ok/log")"; fi

# 27. Stale service health/start check
run_u start_services '
DEPLOY=([ROLE]=all-in-one)
seed_active mariadb openvswitch
upgrade_start_services
service_active httpd && echo HTTPD_STARTED
service_active openstack-nova-compute && echo COMPUTE_STARTED
'
check_ok "services: upgrade_start_services starts every controlled role unit" 'HTTPD_STARTED'

run_u upstream_health_units '
[ -n "$(upgrade_health_units controller)" ] && echo HEALTH_UNITS_OK
'
check_ok "services: health unit list exists for controller" 'HEALTH_UNITS_OK'

# 28. A skipped configuration phase must fail the post-upgrade health check
run_u health_skipped '
DEPLOY=([ROLE]=all-in-one)
SKIPPED_PHASES="nova"
upgrade_verify_health
'
check_fail "health: a skipped configuration phase fails the post-upgrade health check" 'phases were skipped: nova'

# 29. A completed leftover state is archived before the next transition check
run_u complete_state_archive '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_backup "$UPGRADE_DIR/backup-x"
seed_state complete complete 1 1 "httpd" "$UPGRADE_DIR/backup-x"
upgrade_load_record() { [ ! -e "$UPGRADE_STATE_FILE" ] && echo ARCHIVED_BEFORE_LOAD; die "stop-after-archive"; }
UPGRADE_STATE=(); UPGRADE_ACTIVE=0
trap "_on_err \$LINENO" ERR
upgrade_run_locked
'
check_fail "resume: a completed leftover state is archived before the next transition check" 'ARCHIVED_BEFORE_LOAD'

# 30. Prior simple refusal tests preserved (no record, unapproved old, repo-url)
run_u legacy_norecord '
cmd_upgrade
'
check_fail "refusal: no deployment record refuses upgrade" 'no deployment record'

run_u legacy_unapproved_old '
deploy_load() { DEPLOY=([ROLE]=all-in-one [RPM_SET_SHA256]="3333333333333333333333333333333333333333333333333333333333333333" [RPM_SET_DIR]="/tmp/none"); }
DEPLOYMENT_FILE="/tmp/none"
upgrade_load_record
'
check_fail "refusal: old set not in transition allowlist is refused" 'not an allowed upgrade source'

# 31. Signal cleanup: SIGTERM releases the operation lock and exits 143
SIGST="$T/signal_lock"; mkdir -p "$SIGST/etc" "$SIGST/var"
(
    cd "$T"
    env -i PATH="$T/bin:$PATH" HOME="$SIGST" LANG=C HAGISTACK_LIB_ONLY=1 \
        HAGISTACK_ETC="$SIGST/etc" HAGISTACK_STATE="$SIGST/var" NO_COLOR=1 \
        SIG_SLEEPER_FILE="$SIGST/sleeper" bash -c '
        set -euo pipefail
        source "$1"
        SUDO=""
        trap - ERR
        _need_privilege() { :; }
        operation_lock_acquire "signal-test"
        sleep 30 & echo "$!" > "$SIG_SLEEPER_FILE"
        echo SIGNAL_LOCK_READY
        wait $!
    ' _ "$HS" >"$SIGST/out" 2>&1 &
    child=$!
    ready=0
    for _ in $(seq 1 100); do
        if grep -q '^SIGNAL_LOCK_READY$' "$SIGST/out" 2>/dev/null; then ready=1; break; fi
        kill -0 "$child" 2>/dev/null || break
        sleep 0.1
    done
    if [ "$ready" -eq 1 ]; then
        kill -TERM "$child" 2>/dev/null || true
        wait "$child"; rc=$?
        [ -f "$SIGST/sleeper" ] && kill "$(cat "$SIGST/sleeper")" 2>/dev/null || true
        if [ "$rc" -eq 143 ] && [ ! -e "$SIGST/var/lock" ] \
           && grep -q 'interrupted by SIGTERM (exit 143)' "$SIGST/out"; then
            pass "lock: SIGTERM runs signal cleanup, releases the lock and exits 143"
        else
            fail "lock: SIGTERM cleanup" "rc=$rc lock=$([ -e "$SIGST/var/lock" ] && echo present || echo gone) out=$(cat "$SIGST/out")"
        fi
    else
        kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true
        fail "lock: SIGTERM cleanup" "child did not become ready: $(cat "$SIGST/out" 2>/dev/null)"
    fi
)

# 32. Backup verification must not treat a grep -q SIGPIPE as a bad backup
run_u backup_tar_sigpipe '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
seed_backup "$UPGRADE_DIR/backup-x"
seq 1 20000 | sed "s/^/etc\\/f/" > "$HAGISTACK_STATE/big-listing"
mkdir -p "$HAGISTACK_STATE/fakebin"
cat > "$HAGISTACK_STATE/fakebin/tar" <<SH
#!/bin/sh
case "\$*" in
  *rabbitmq-data.tar*) echo "rabbitmq/.erlang.cookie" ;;
  *config.tar*)
    echo "etc/deployment.env"
    sleep 0.2
    cat "\$HAGISTACK_STATE/big-listing" ;;
  *) exec /usr/bin/tar "\$@" ;;
esac
SH
chmod +x "$HAGISTACK_STATE/fakebin/tar"
PATH="$HAGISTACK_STATE/fakebin:$PATH"
hash -r
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
echo VERIFY_OK
'
check_ok "backup: verification reads the full config listing (no SIGPIPE from grep -q)" VERIFY_OK

# 33. M-12: fixed production backup paths, backup content, extraction restore and sudo path
run_u m12_backup_ok '
UPGRADE_STATE=([FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one)
DEPLOY=([ROLE]=all-in-one)
$SUDO install -d -p "$HAGISTACK_ETC/keystone" "$HAGISTACK_ETC/conf.d"
printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
printf "secret-config-value\n" > "$HAGISTACK_ETC/keystone/keystone.conf"
printf "vhost\n" > "$HAGISTACK_ETC/conf.d/api.conf"
$SUDO install -d -m 0700 "$UPGRADE_DIR"
printf "{\"synthetic_definitions\":true}\n" > "$UPGRADE_DIR/rabbitmq-pre-upgrade-definitions.json"
printf "feature_flags_begin\nclassic_queue_default_version\tenabled\nfeature_flags_end\n" > "$UPGRADE_DIR/rabbitmq-pre-upgrade-state.txt"
mkdir -p "$HAGISTACK_STATE/oldset" && printf "old-rpm\n" > "$HAGISTACK_STATE/oldset/x.rpm"
UPGRADE_OLD_SET_DIR="$HAGISTACK_STATE/oldset"
fake_sudo() { echo "SUDO $*" >> "$FAKE_LOG"; "$@"; }
SUDO=fake_sudo
upgrade_backup
bdir="$(ls -d "$UPGRADE_DIR"/backup-* | head -1)"
[ -f "$bdir/config.tar" ] && [ -f "$bdir/openstack-databases.sql" ] && [ -f "$bdir/SHA256SUMS" ] && echo BACKUP_FILES
[ -f "$bdir/rabbitmq-definitions.json" ] && echo RABBITMQ_DEFINITIONS_OK
[ -s "$bdir/rabbitmq-data.tar" ] && [ -s "$bdir/rabbitmq-config.tar" ] && [ -s "$bdir/rabbitmq-pre-upgrade-state.txt" ] && [ -s "$bdir/old-rpms.tar" ] && echo RABBITMQ_AND_OLD_RPM_BACKUP_OK
rmq_data_list="$(tar -tf "$bdir/rabbitmq-data.tar")"
grep -qE "(^|/)\.erlang\.cookie$" <<<"$rmq_data_list" && echo RABBITMQ_COOKIE_BACKED_UP
( cd "$bdir" && sha256sum -c SHA256SUMS >/dev/null ) && echo SHA_OK
mkdir -p "$HAGISTACK_STATE/restore"
tar -xf "$bdir/config.tar" -C "$HAGISTACK_STATE/restore"
cmp -s "$HAGISTACK_ETC/keystone/keystone.conf" "$HAGISTACK_STATE/restore$HAGISTACK_ETC/keystone/keystone.conf" && echo RESTORE_CONTENT_OK
grep -q "^SUDO install" "$FAKE_LOG" && grep -q "^SUDO tar" "$FAKE_LOG" && echo SUDO_PATH_OK
upgrade_backup_verify "$bdir" all-in-one && echo VERIFY_OK
'
check_ok "M-12: normal backup includes config, verifies, restores, and uses the sudo path" 'RESTORE_CONTENT_OK'
check_ok "M-12: normal backup includes RabbitMQ definitions" '^RABBITMQ_DEFINITIONS_OK$'
check_ok "P3-E M-23: verified backup includes consistent RabbitMQ data/config, pre-flag state and old RPM set" '^RABBITMQ_AND_OLD_RPM_BACKUP_OK$'
check_ok "P3-E M-23: RabbitMQ data backup contains .erlang.cookie" '^RABBITMQ_COOKIE_BACKED_UP$'

run_u m12_env_ignored '
UPGRADE_EXTRA_CONFIG_DIRS=""
HAGISTACK_TEST_BACKUP_PATHS="$HAGISTACK_ETC"
out="$(upgrade_config_backup_paths all-in-one)"
[ "$out" = "$HAGISTACK_ETC" ] && echo ENV_IGNORED
'
check_ok "M-12: legacy UPGRADE_EXTRA_CONFIG_DIRS has no effect on the backup path list" 'ENV_IGNORED'
if grep -q 'UPGRADE_EXTRA_CONFIG_DIRS' "$HS"; then
    # The variable name may remain in comments only; no code may read it.
    if grep -v '^[[:space:]]*#' "$HS" | grep -q 'UPGRADE_EXTRA_CONFIG_DIRS'; then
        fail "M-12: product code still reads UPGRADE_EXTRA_CONFIG_DIRS"
    else
        pass "M-12: product code never reads UPGRADE_EXTRA_CONFIG_DIRS (comment-only reference)"
    fi
else
    pass "M-12: product code contains no UPGRADE_EXTRA_CONFIG_DIRS reference"
fi

run_u m12_empty_override '
unset HAGISTACK_TEST_BACKUP_PATHS
HAGISTACK_TEST_BACKUP_PATHS=
upgrade_config_backup_paths all-in-one
'
check_fail "M-12: empty test override is refused instead of silently omitting configuration" 'empty|refusing to omit'

run_u m12_bad_override '
HAGISTACK_TEST_BACKUP_PATHS="relative/path"
upgrade_config_backup_paths all-in-one
'
check_fail "M-12: relative test override path is refused" 'invalid test backup path'

run_u m12_traversal_override '
HAGISTACK_TEST_BACKUP_PATHS="/tmp/../etc"
upgrade_config_backup_paths all-in-one
'
check_fail "M-12: path traversal in test override is refused" 'invalid test backup path'

run_u m12_missing_required '
HAGISTACK_TEST_BACKUP_PATHS="$HAGISTACK_STATE/does-not-exist"
upgrade_config_backup_paths all-in-one
'
check_fail "M-12: a missing required backup path is refused" 'missing or a symlink'

run_u m12_missing_stops_before_db '
UPGRADE_STATE=([FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one)
DEPLOY=([ROLE]=all-in-one)
HAGISTACK_TEST_BACKUP_PATHS="$HAGISTACK_ETC $HAGISTACK_STATE/missing-dir"
upgrade_backup
'
check_fail "M-12: missing required path stops upgrade backup before the DB dump/RPM changes" 'missing or a symlink|missing required|configuration'
if ! grep -q '^mariadb-dump' "$T/m12_missing_stops_before_db/log"; then pass "M-12: no DB dump or package action after missing required backup path"; else fail "M-12: DB dump ran despite missing config path"; fi

run_u m12_symlink_required '
mkdir -p "$HAGISTACK_STATE/real"
ln -s "$HAGISTACK_STATE/real" "$HAGISTACK_STATE/link"
HAGISTACK_TEST_BACKUP_PATHS="$HAGISTACK_STATE/link"
upgrade_config_backup_paths all-in-one
'
check_fail "M-12: symlinked required backup path is refused" 'missing or a symlink'

# 34. P3-D3 RabbitMQ/Erlang staged transition precheck and runtime classification
run_u rabbitmq_class_final '
rpm() {
  case "$*" in
    *"-q --qf"*"rabbitmq-server"*) printf "0:4.4.2-1.el8\tnoarch\n" ;;
    *"-q --qf"*"erlang-erts"*) return 1 ;;
    *"-q --qf"*"erlang"*) printf "0:29.2-1.el10\tx86_64\n" ;;
    *"-qa --qf"*) printf "bash\n" ;;
    *) return 1 ;;
  esac
}
echo "CLASS=$(rabbitmq_runtime_class)"
upgrade_rabbitmq_transition_precheck
echo PRECHECK_OK
'
check_ok "RabbitMQ: final 4.4.2/OTP 29.2 is classified final and accepted by precheck" 'CLASS=final'

run_u rabbitmq_class_old '
rpm() {
  case "$*" in
    *"-q --qf"*"rabbitmq-server"*) printf "0:3.13.7-1.el10\tx86_64\n" ;;
    *"-q --qf"*"erlang-erts"*) printf "0:26.2.5-1.el10\tx86_64\n" ;;
    *"-q --qf"*"erlang"*) return 1 ;;
    *"-qa --qf"*) printf "erlang-erts\nerlang-kernel\n" ;;
    *) return 1 ;;
  esac
}
echo "CLASS=$(rabbitmq_runtime_class)"
upgrade_rabbitmq_transition_precheck
echo OLD_ACCEPTED_FOR_STAGED_MIGRATION
'
check_ok "RabbitMQ: old 3.13.7/OTP 26.2.5 is classified old and accepted only for staged migration after backup" 'OLD_ACCEPTED_FOR_STAGED_MIGRATION'

run_u rabbitmq_class_intermediate '
rpm() {
  case "$*" in
    *"-q --qf"*"rabbitmq-server"*) printf "0:4.2.8-1.el8\tnoarch\n" ;;
    *"-q --qf"*"erlang-erts"*) return 1 ;;
    *"-q --qf"*"erlang"*) printf "0:27.3.4.21-1.el10\tx86_64\n" ;;
    *"-qa --qf"*) printf "bash\n" ;;
    *) return 1 ;;
  esac
}
echo "CLASS=$(rabbitmq_runtime_class)"
upgrade_rabbitmq_transition_precheck
echo INTERMEDIATE_ACCEPTED
'
check_ok "RabbitMQ: intermediate 4.2.8/OTP 27.3.4.21 is classified intermediate and accepted" 'INTERMEDIATE_ACCEPTED'

run_u rabbitmq_class_unknown '
rpm() {
  case "$*" in
    *"-q --qf"*"rabbitmq-server"*) printf "0:4.1.8-1.el10\tx86_64\n" ;;
    *"-q --qf"*"erlang-erts"*) return 1 ;;
    *"-q --qf"*"erlang"*) printf "0:27.3.4.21-1.el10\tx86_64\n" ;;
    *"-qa --qf"*) printf "bash\n" ;;
    *) return 1 ;;
  esac
}
upgrade_rabbitmq_transition_precheck
'
check_fail "RabbitMQ: unknown runtime is refused before state, backup or package action" 'unsupported RabbitMQ/Erlang runtime'

run_u rabbitmq_precheck_missing '
rpm() { return 1; }
upgrade_rabbitmq_transition_precheck
'
check_fail "RabbitMQ: a controller/all-in-one without rabbitmq-server is refused" 'rabbitmq-server is not installed'

run_u rabbitmq_precheck_compute '
DEPLOY=([ROLE]=compute)
rpm() { return 0; }
upgrade_rabbitmq_transition_precheck
echo COMPUTE_SKIP
'
check_ok "RabbitMQ: compute-only role skips the broker runtime precheck" 'COMPUTE_SKIP'

run_u rabbitmq_guard_atomic '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\nRPM_SET_SHA256=%s\n" "$TEST_OLD" > "$HAGISTACK_ETC/deployment.env"
mkdir -p "$HAGISTACK_STATE/oldset"
seed_active httpd
upgrade_rabbitmq_transition_precheck() { die "old RabbitMQ requires staged migration"; }
UPGRADE_ALLOWED_TRANSITIONS="$TEST_OLD:$TEST_NEW"
RPM_SOURCE=build; CHECK_ONLY=0
upgrade_load_record() { load_stub; }
phase_rpm_source() { RPM_SET_SHA256="$TEST_NEW"; RPM_SET_DIR="$HAGISTACK_STATE/newset"; }
UPGRADE_RECORDING_FAILURE=0
trap "_on_err \$LINENO" ERR
upgrade_run_locked
echo SHOULD_NOT_REACH
'
check_fail "RabbitMQ: precheck refusal happens before upgrade state is created" 'staged migration'
if [ ! -e "$T/rabbitmq_guard_atomic/var/upgrade/state.env" ] && ! grep -q '^stop \|^start \|^mariadb-dump\|^phase_repos\|^phase_packages' "$T/rabbitmq_guard_atomic/log"; then
    pass "RabbitMQ: refusal before upgrade state leaves services, backup and RPMs untouched"
else
    fail "RabbitMQ: refusal still changed state/services/backup" "$(cat "$T/rabbitmq_guard_atomic/log" 2>/dev/null)"
fi

# 35. P3-D M-12 backup path coverage and P3-D3 quorum config statics
run_u m12_paths '
for p in /etc/rabbitmq /var/lib/rabbitmq /etc/openvswitch /var/lib/openvswitch; do
  case " $UPGRADE_CONFIG_PATHS_ALL " in *" $p "*) echo "PATH $p" ;; *) echo "MISSING $p" ;; esac
done
'
for p in /etc/rabbitmq /var/lib/rabbitmq /etc/openvswitch /var/lib/openvswitch; do
    check_ok "M-12: fixed backup path $p is present" "^PATH ${p}$"
done
if grep -q '^MISSING ' <<<"$OUT"; then
    fail "M-12: required RabbitMQ/OVSDB backup paths missing" "$OUT"
else
    pass "M-12: all RabbitMQ/OVSDB paths are in UPGRADE_CONFIG_PATHS_ALL"
fi
for needle in 'rabbit_quorum_queue true' 'rabbit_transient_quorum_queue true' 'rabbit_stream_fanout true' 'use_queue_manager true'; do
    if grep -qF "$needle" "$HS"; then pass "P3-D3: hagistack configures $needle"; else fail "P3-D3: missing $needle"; fi
done
for needle in 'preconfigure_messaging_quorum_for_upgrade()' 'before any service starts'; do
    if grep -qF "$needle" "$HS"; then pass "P3-E: upgrade preconfigures messaging quorum ($needle)"; else fail "P3-E: missing upgrade messaging preconfiguration $needle"; fi
done
if [ "$(grep -c 'preconfigure_messaging_quorum_for_upgrade' "$HS")" -ge 3 ]; then
    pass "P3-E: messaging preconfiguration is defined and called on controller and compute branches"
else
    fail "P3-E: messaging preconfiguration call sites missing"
fi
if grep -qF 'deprecated_features.permit.transient_nonexcl_queues = true' "$HS"; then
    fail "P3-D3: product still writes the deprecated transient_nonexcl_queues opt-in"
else
    pass "P3-D3: product no longer writes the deprecated transient_nonexcl_queues opt-in"
fi

# 35b. P3-D: staged RabbitMQ migration must remove the split RDO Erlang/RabbitMQ
# closure before installing the monolithic upstream Erlang package. The guarded
# rpm listing must not be a grep -q pipeline under pipefail (SIGPIPE false negative).
run_u rmq_migrate_removes_old_first '
unset -f upgrade_rabbitmq_migrate_runtime
source "$1"
DEPLOY=([ROLE]=all-in-one)
UPGRADE_DIR="$HAGISTACK_STATE/upgrade"
RABBITMQ_STAGED_REPO_FILE="$HAGISTACK_STATE/staged.repo"
EXTERNAL_DEPS_SIGNED_REPO_FILE="$HAGISTACK_STATE/signed.repo"
: > "$EXTERNAL_DEPS_SIGNED_REPO_FILE"
echo old > "$HAGISTACK_STATE/rmq.class"
service_active() { return 1; }
wait_for() { :; }
rabbitmq_staged_prepare() { echo staged_prepare >> "$FAKE_LOG"; }
rabbitmq_start_for_migration() { echo "start_for_migration $1" >> "$FAKE_LOG"; }
rabbitmq_runtime_class() { cat "$HAGISTACK_STATE/rmq.class"; }
rpm() {
  case " $* " in
    *" -qa --qf "*)
      if [ -f "$HAGISTACK_STATE/removed" ]; then printf "bash\n"; else printf "erlang-erts\nrabbitmq-server\n"; fi ;;
    *) return 1 ;;
  esac
}
dnf() {
  echo "dnf $*" >> "$FAKE_LOG"
  case " $* " in
    *" remove rabbitmq-server erlang-* "*) : > "$HAGISTACK_STATE/removed" ;;
    *" install rabbitmq-server erlang "*) echo intermediate > "$HAGISTACK_STATE/rmq.class" ;;
    *" upgrade rabbitmq-server erlang "*) echo final > "$HAGISTACK_STATE/rmq.class" ;;
  esac
  return 0
}
upgrade_rabbitmq_migrate_runtime
echo MIGRATE_DONE
'
check_ok "RabbitMQ staged migration: old runtime moves through intermediate to final" 'MIGRATE_DONE'
if grep -q '^dnf .* remove rabbitmq-server erlang-\*' "$T/rmq_migrate_removes_old_first/log" \
   && grep -q '^dnf .* install rabbitmq-server erlang$' "$T/rmq_migrate_removes_old_first/log"; then
    pass "RabbitMQ staged migration: legacy rabbitmq-server/erlang-* removed before staged install"
else
    fail "RabbitMQ staged migration: legacy closure removal missing" "$(cat "$T/rmq_migrate_removes_old_first/log" 2>/dev/null)"
fi

# 35c. P3-D: upgrade role package lists include own new required packages.
run_u role_packages '
for role in controller compute all-in-one; do
  out="$(upgrade_role_packages "$role")"
  grep -qxF openvswitch3.5-selinux-policy <<<"$out" || { echo "MISSING selinux policy in $role"; exit 1; }
done
ctl="$(upgrade_role_packages controller)"
cmp="$(upgrade_role_packages compute)"
all="$(upgrade_role_packages all-in-one)"
grep -qxF openstack-keystone <<<"$ctl" && grep -qxF openstack-nova-compute <<<"$all" \
  && ! grep -qxF openstack-nova-compute <<<"$ctl" \
  && grep -qxF openstack-nova-compute <<<"$cmp" \
  && ! grep -qxF openstack-keystone <<<"$cmp" && echo ROLE_PKGS_OK
'
check_ok "upgrade role package lists: new required OVS SELinux policy is covered for every role" 'ROLE_PKGS_OK'

# 35d. P3-D: legacy non-durable exchanges must be cleaned even when there are
# no legacy classic queues left (RabbitMQ 4 migration can leave only the old
# non-durable exchange; the old early return skipped it).
run_u rmq_clean_exchange_without_queues '
rabbitmq_reachable() { return 0; }
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_queues "*)
      printf "name\ttype\tdurable\tauto_delete\tmessages\n"
      printf "compute\tquorum\ttrue\tfalse\t0\n" ;;
    *" list_connections "*) return 0 ;;
    *" list_exchanges "*)
      printf "name\ttype\tdurable\tauto_delete\n"
      printf "\tdirect\ttrue\tfalse\n"
      printf "amq.topic\ttopic\ttrue\tfalse\n"
      printf "nova\ttopic\tfalse\tfalse\n" ;;
    *" eval "*"rabbit_exchange:delete"*"<<110,111,118,97>>"*) printf "ok\n" ;;
    *) return 1 ;;
  esac
  return 0
}
rabbitmq_clean_legacy_queues
echo CLEAN_OK
'
check_ok "RabbitMQ legacy cleanup: no classic queues still cleans the non-durable exchange" 'CLEAN_OK'
if grep -q '^rabbitmqctl -q eval rabbit_exchange:delete(rabbit_misc:r(.*<<110,111,118,97>>.*' "$T/rmq_clean_exchange_without_queues/log"; then
    pass "RabbitMQ legacy cleanup: old non-durable exchange nova was deleted"
else
    fail "RabbitMQ legacy cleanup: non-durable exchange was not deleted" "$(cat "$T/rmq_clean_exchange_without_queues/log" 2>/dev/null)"
fi

# 36. P3-D: reconcile installed packages to exact target NEVRA/arch after an
# OS minor upgrade installed a newer signed distro rebuild of the same name.
run_u reconcile_mismatch '
mkdir -p "$HAGISTACK_STATE/repo"
older="$HAGISTACK_STATE/repo/python3-older-1.0-1.el10.noarch.rpm"
same="$HAGISTACK_STATE/repo/python3-same-2.0-1.el10.noarch.rpm"
rpm() {
  if [ "$1" = "-qp" ]; then
    case "$3" in
      "%{NAME}") case "$4" in *older*) echo python3-older ;; *) echo python3-same ;; esac ;;
      "%{EPOCHNUM}:%{VERSION}-%{RELEASE}") case "$4" in *older*) echo "0:1.0-1.el10" ;; *) echo "0:2.0-1.el10" ;; esac ;;
      "%{ARCH}") echo noarch ;;
      *) return 1 ;;
    esac
  elif [ "$1" = "-q" ]; then
    case "$4" in
      python3-older) printf "0:1.0-2.el10\tnoarch\n" ;;
      python3-same) printf "0:2.0-1.el10\tnoarch\n" ;;
      *) return 1 ;;
    esac
  else
    return 1
  fi
}
upgrade_reconcile_target_files "$same" "$older"
echo RECONCILE_DONE
'
check_ok "package reconciliation: mismatched installed package is reconciled with dnf install of the exact target file" 'RECONCILE_DONE'
if grep -q '^dnf .* install .*python3-older-1.0-1.el10.noarch.rpm' "$T/reconcile_mismatch/log" \
   && ! grep -q 'install .*python3-same-2.0-1.el10.noarch.rpm' "$T/reconcile_mismatch/log"; then
    pass "package reconciliation: only the mismatched local RPM is passed to dnf install"
else
    fail "package reconciliation: unexpected dnf install arguments" "$(cat "$T/reconcile_mismatch/log" 2>/dev/null)"
fi

run_u reconcile_clean '
mkdir -p "$HAGISTACK_STATE/repo"
f="$HAGISTACK_STATE/repo/python3-same-2.0-1.el10.noarch.rpm"
rpm() {
  if [ "$1" = "-qp" ]; then
    case "$3" in
      "%{NAME}") echo python3-same ;;
      "%{EPOCHNUM}:%{VERSION}-%{RELEASE}") echo "0:2.0-1.el10" ;;
      "%{ARCH}") echo noarch ;;
      *) return 1 ;;
    esac
  elif [ "$1" = "-q" ]; then printf "0:2.0-1.el10\tnoarch\n"
  else return 1
  fi
}
upgrade_reconcile_target_files "$f"
echo CLEAN_DONE
'
check_ok "package reconciliation: matching installed package needs no dnf call" 'CLEAN_DONE'
if [ ! -s "$T/reconcile_clean/log" ]; then
    pass "package reconciliation: no package command ran when all target NEVRAs match"
else
    fail "package reconciliation: unexpected dnf call" "$(cat "$T/reconcile_clean/log")"
fi

run_u reconcile_fail '
mkdir -p "$HAGISTACK_STATE/repo"
f="$HAGISTACK_STATE/repo/python3-older-1.0-1.el10.noarch.rpm"
rpm() {
  if [ "$1" = "-qp" ]; then
    case "$3" in
      "%{NAME}") echo python3-older ;;
      "%{EPOCHNUM}:%{VERSION}-%{RELEASE}") echo "0:1.0-1.el10" ;;
      "%{ARCH}") echo noarch ;;
      *) return 1 ;;
    esac
  elif [ "$1" = "-q" ]; then printf "0:1.0-2.el10\tnoarch\n"
  else return 1
  fi
}
export FAKE_DNF_FAIL=1
upgrade_reconcile_target_files "$f"
'
check_fail "package reconciliation: dnf install failure stops with backup-intact message" 'reconciling installed packages.*failed|backup is intact'

# 37. P3-E M-23: backup-before-feature-flags, confined RabbitMQ unit, cleanup guards
stop_body="$(awk '/^upgrade_stop_services\(\) \{/{f=1} f&&/^}/{f=0} f' "$HS")"
if grep -q "enable_feature_flag" <<<"$stop_body"; then
    fail "P3-E M-23: feature flags are never enabled before the verified backup" "upgrade_stop_services still enables feature flags"
else
    pass "P3-E M-23: upgrade_stop_services captures definitions/state without enabling feature flags"
fi
if grep -q "rabbitmq-pre-upgrade-state.txt" <<<"$stop_body" && grep -q "list_feature_flags" <<<"$stop_body"; then
    pass "P3-E M-23: upgrade_stop_services records the pre-upgrade feature-flag state"
else
    fail "P3-E M-23: pre-upgrade RabbitMQ state capture missing"
fi

run_u rmq_flags_after_backup_old '
DEPLOY=([ROLE]=all-in-one)
HAS_SYSTEMD=0
rabbitmq_runtime_class() { echo old; }
rabbitmq_confined_unit() { echo "confined_unit" >> "$FAKE_LOG"; }
rabbitmq_reachable() { return 0; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_feature_flags "*)
      printf "Listing feature flags ...\\nname\\tstate\\nclassic_queue_default_version\\tenabled\\n"
      if [ -f "$HAGISTACK_STATE/khepri" ]; then printf "khepri_db\\tenabled\\n"; else printf "khepri_db\\tdisabled\\n"; fi ;;
    *" enable_feature_flag all "*)
      printf "enabled\\n" > "$HAGISTACK_STATE/flags_enabled" ;;
    *) return 0 ;;
  esac
  return 0
}
upgrade_rabbitmq_enable_flags_after_backup
[ -f "$HAGISTACK_STATE/flags_enabled" ] && echo FLAGS_ENABLED_AFTER_BACKUP
'
check_ok "P3-E M-23: old RabbitMQ enables stable flags only in the post-backup step" 'FLAGS_ENABLED_AFTER_BACKUP'
f="$T/rmq_flags_after_backup_old/log"
s1=$(grep -n "^start rabbitmq-server$" "$f" | head -1 | cut -d: -f1)
e1=$(grep -n "^rabbitmqctl enable_feature_flag all$" "$f" | head -1 | cut -d: -f1)
p1=$(grep -n "^stop rabbitmq-server$" "$f" | head -1 | cut -d: -f1)
if [ -n "$s1" ] && [ -n "$e1" ] && [ -n "$p1" ] && [ "$s1" -lt "$e1" ] && [ "$e1" -lt "$p1" ]; then
    pass "P3-E M-23: old runtime sequence start -> list flags -> enable all -> stop"
else
    fail "P3-E M-23: unexpected old-runtime flag sequence" "$(cat "$f")"
fi
if grep -q "^confined_unit$" "$f"; then pass "P3-E: flag step applies the confined rabbitmq unit drop-in"; else fail "P3-E: confined unit not applied before flag step"; fi

run_u rmq_flags_khepri_enabled '
DEPLOY=([ROLE]=all-in-one)
HAS_SYSTEMD=0
rabbitmq_runtime_class() { echo old; }
rabbitmq_confined_unit() { :; }
rabbitmq_reachable() { return 0; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_feature_flags "*)
      printf "name\\tstate\\nkhepri_db\\tenabled\\n" ;;
    *" enable_feature_flag "*)
      echo "SHOULD_NOT_ENABLE" >> "$FAKE_LOG" ;;
  esac
  return 0
}
upgrade_rabbitmq_enable_flags_after_backup
'
check_fail "P3-E M-23: khepri_db already enabled is refused before any flag change" 'khepri_db is enabled'
if grep -q SHOULD_NOT_ENABLE "$T/rmq_flags_khepri_enabled/log"; then fail "P3-E M-23: enable_feature_flag ran after khepri refusal"; else pass "P3-E M-23: no feature flag change after khepri refusal"; fi

run_u rmq_flags_khepri_turns_on '
DEPLOY=([ROLE]=all-in-one)
HAS_SYSTEMD=0
rabbitmq_runtime_class() { echo old; }
rabbitmq_confined_unit() { :; }
rabbitmq_reachable() { return 0; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_feature_flags "*)
      if [ -f "$HAGISTACK_STATE/khepri" ]; then printf "name\\tstate\\nkhepri_db\\tenabled\\n"; else printf "name\\tstate\\nkhepri_db\\tdisabled\\n"; fi ;;
    *" enable_feature_flag all "*)
      printf "1\\n" > "$HAGISTACK_STATE/khepri" ;;
  esac
  return 0
}
upgrade_rabbitmq_enable_flags_after_backup
'
check_fail "P3-E M-23: khepri_db becoming enabled on 3.13 is refused" 'khepri_db became enabled'

run_u rmq_flags_compute_skip '
DEPLOY=([ROLE]=compute)
rabbitmq_runtime_class() { echo "MUST_NOT_CLASSIFY" >> "$FAKE_LOG"; echo old; }
upgrade_rabbitmq_enable_flags_after_backup
echo COMPUTE_SKIP
'
check_ok "P3-E M-23: compute role skips RabbitMQ feature-flag preparation" 'COMPUTE_SKIP'
if [ -s "$T/rmq_flags_compute_skip/log" ]; then fail "P3-E M-23: compute role touched RabbitMQ" "$(cat "$T/rmq_flags_compute_skip/log")"; else pass "P3-E M-23: compute role performed no RabbitMQ action"; fi

run_u rmq_flags_final_resume '
unset -f upgrade_rabbitmq_migrate_runtime
source "$1"
DEPLOY=([ROLE]=all-in-one)
HAS_SYSTEMD=0
rabbitmq_runtime_class() { echo final; }
rabbitmq_confined_unit() { echo "confined_unit" >> "$FAKE_LOG"; }
rabbitmq_reachable() { return 0; }
: > "$FAKE_SD_DIR/rabbitmq-server.active"
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" enable_feature_flag all "*) return 0 ;;
    *) return 0 ;;
  esac
}
upgrade_rabbitmq_migrate_runtime
echo FINAL_RESUME_OK
'
check_ok "P3-E M-23: resumed final RabbitMQ stack verifies flags and stays confined" 'FINAL_RESUME_OK'
if grep -q "^start rabbitmq-server$" "$T/rmq_flags_final_resume/log"; then fail "P3-E M-23: final resume restarted an active RabbitMQ"; else pass "P3-E M-23: final resume did not restart an active RabbitMQ"; fi
if grep -q "^rabbitmqctl enable_feature_flag all$" "$T/rmq_flags_final_resume/log" && grep -q "^confined_unit$" "$T/rmq_flags_final_resume/log"; then
    pass "P3-E M-23: final stack resume enables stable flags and applies the confined unit"
else
    fail "P3-E M-23: final stack resume missing flag/unit verification" "$(cat "$T/rmq_flags_final_resume/log")"
fi

run_u rmq_controller_listener_isolation '
DEPLOY=([ROLE]=controller)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
conf="$HAGISTACK_TEST_RABBITMQ_CONFIG_DIR/rabbitmq.conf"
rabbitmq_upgrade_isolate_controller_listener
grep -qxF "listeners.tcp.default = 127.0.0.1:5672" "$conf" && echo ISOLATED_LINE_OK
grep -qxF "# hagistack upgrade: controller broker listens on loopback only until old computes are upgraded" "$conf" && echo ISOLATED_MARK_OK
rabbitmq_upgrade_isolate_controller_listener
[ "$(grep -c "^listeners\\.tcp\\.default = 127\\.0\\.0\\.1:5672$" "$conf")" = "1" ] && echo ISOLATE_IDEMPOTENT_OK
rabbitmq_upgrade_remove_listener_marker
if grep -qF "listeners.tcp.default" "$conf" || grep -qF "controller broker listens on loopback" "$conf"; then echo STILL_PRESENT; else echo REMOVED_OK; fi
'
check_ok "P3-E controller migration: listener isolation marker and loopback line are written" '^ISOLATED_LINE_OK$'
check_ok "P3-E controller migration: listener isolation comment marker is written" '^ISOLATED_MARK_OK$'
check_ok "P3-E controller migration: listener isolation is idempotent" '^ISOLATE_IDEMPOTENT_OK$'
check_ok "P3-E controller migration: temporary listener marker is removed cleanly" '^REMOVED_OK$'

run_u rmq_listener_compute_noop '
DEPLOY=([ROLE]=compute)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmq_upgrade_isolate_controller_listener
if [ -e "$HAGISTACK_TEST_RABBITMQ_CONFIG_DIR/rabbitmq.conf" ] && grep -qF "listeners.tcp.default" "$HAGISTACK_TEST_RABBITMQ_CONFIG_DIR/rabbitmq.conf"; then echo CHANGED; else echo NOOP_OK; fi
'
check_ok "P3-E controller migration: compute listener code is unchanged" '^NOOP_OK$'

# R3-R2: an all-in-one with remote compute nodes (compute-add) needs the same
# isolation; without it RabbitMQ 4.4 refused to boot on the real 2-node path
# (failed_to_deny_deprecated_features [transient_nonexcl_queues]).
run_u rmq_listener_all_in_one_isolated '
DEPLOY=([ROLE]=all-in-one)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmq_reachable() { return 0; }
conf="$HAGISTACK_TEST_RABBITMQ_CONFIG_DIR/rabbitmq.conf"
rabbitmq_upgrade_isolate_controller_listener
grep -qxF "listeners.tcp.default = 127.0.0.1:5672" "$conf" && echo AIO_ISOLATED_OK
: > "$FAKE_SD_DIR/rabbitmq-server.active"
rabbitmq_upgrade_restore_controller_listener
if grep -qF "listeners.tcp.default" "$conf"; then echo STILL_PRESENT; else echo AIO_RESTORED_OK; fi
'
check_ok "R3-R2 all-in-one migration: broker isolated to loopback (remote computes cannot declare transient queues)" '^AIO_ISOLATED_OK$'
check_ok "R3-R2 all-in-one migration: listener restored after cleanup" '^AIO_RESTORED_OK$'

run_u rmq_controller_early_failure_removes_listener '
DEPLOY=([ROLE]=controller)
UPGRADE_STATE=([ROLE]=controller [WAS_ACTIVE]=httpd)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
conf="$HAGISTACK_TEST_RABBITMQ_CONFIG_DIR/rabbitmq.conf"
rabbitmq_upgrade_isolate_controller_listener
upgrade_restore_services_on_early_failure repos
if grep -qF "listeners.tcp.default" "$conf"; then echo STILL_PRESENT; else echo EARLY_RESTORE_OK; fi
'
check_ok "P3-E controller migration: early pre-DB failure removes the temporary listener before restoring services" '^EARLY_RESTORE_OK$'

run_u rmq_controller_listener_restore '
DEPLOY=([ROLE]=controller)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmq_reachable() { return 0; }
conf="$HAGISTACK_TEST_RABBITMQ_CONFIG_DIR/rabbitmq.conf"
rabbitmq_upgrade_isolate_controller_listener
: > "$FAKE_SD_DIR/rabbitmq-server.active"
rabbitmq_upgrade_restore_controller_listener
if grep -qF "listeners.tcp.default" "$conf"; then echo STILL_PRESENT; else echo RESTORE_CONFIG_OK; fi
grep -q "^restart rabbitmq-server$" "$FAKE_LOG" && echo RESTORE_RESTART_OK
'
check_ok "P3-E controller migration: listener restore removes the temporary config after cleanup" '^RESTORE_CONFIG_OK$'
check_ok "P3-E controller migration: listener restore restarts RabbitMQ on the normal listener" '^RESTORE_RESTART_OK$'

run_u rmq_predeclare_durable_controller '
DEPLOY=([ROLE]=controller)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmq_reachable() { return 0; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_exchanges "*) printf "nova\\ttrue\\nneutron\\ttrue\\n" ;;
    *" eval "*) echo "{ok,fake}" ;;
  esac
  return 0
}
rabbitmq_upgrade_predeclare_durable_exchanges
echo PREDECLARE_DURABLE_OK
'
check_ok "P3-E controller migration: durable nova/neutron exchanges are created before listener restore" '^PREDECLARE_DURABLE_OK$'
if [ "$(grep -c '^rabbitmqctl -q eval rabbit_exchange:declare' "$T/rmq_predeclare_durable_controller/log")" = "2" ]; then
    pass "P3-E controller migration: both durable control exchanges are declared"
else
    fail "P3-E controller migration: durable exchange declarations missing" "$(cat "$T/rmq_predeclare_durable_controller/log" 2>/dev/null)"
fi

run_u rmq_predeclare_nondurable_refused '
DEPLOY=([ROLE]=controller)
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmq_reachable() { return 0; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_exchanges "*) printf "nova\\tfalse\\nneutron\\ttrue\\n" ;;
    *" eval "*) echo "{ok,fake}" ;;
  esac
  return 0
}
rabbitmq_upgrade_predeclare_durable_exchanges
'
check_fail "P3-E controller migration: an existing non-durable control exchange fails closed" "durable RabbitMQ exchange 'nova' is not present"

run_u legacy_ovn_refresh_awk '
upgrade_refresh_legacy_ovn_processes
echo LEGACY_OVN_AWK_OK
'
check_ok "P3-E compute upgrade: legacy OVN refresh awk program parses and runs" '^LEGACY_OVN_AWK_OK$'

run_u legacy_ovn_refresh_confined_noop '
ps() {
  cat <<"EOF"
123 system_u:system_r:openvswitch_t:s0 ovn-controller /usr/bin/ovn-controller -n
124 system_u:system_r:openvswitch_t:s0 ovn-northd /usr/bin/ovn-northd -n
456 unconfined_u:unconfined_r:unconfined_t:s0 awk awk $2 !~ /:openvswitch_t:/ && $0 ~ /ovn-controller/
EOF
}
upgrade_refresh_legacy_ovn_processes
echo NOOP_DONE
'
check_ok "P3-E legacy OVN refresh: confined daemons and its own awk helper are not matches" '^NOOP_DONE$'
if grep -qE '^(start|stop) ovn-' "$T/legacy_ovn_refresh_confined_noop/log"; then
    fail "P3-E legacy OVN refresh: no restart when only confined daemons exist" "$(cat "$T/legacy_ovn_refresh_confined_noop/log")"
else
    pass "P3-E legacy OVN refresh: idempotent re-run leaves OVN units untouched"
fi

run_u legacy_ovn_refresh_unconfined_restarts '
ps() {
  cat <<"EOF"
999999 unconfined_u:unconfined_r:unconfined_service_t:s0 ovn-controller /usr/bin/ovn-controller -n
EOF
}
kill() { echo "kill $*" >> "$FAKE_LOG"; }
sleep() { :; }
upgrade_refresh_legacy_ovn_processes
echo RESTART_DONE
'
check_ok "P3-E legacy OVN refresh: an unconfined legacy daemon still triggers replacement" '^RESTART_DONE$'
if grep -q "^start ovn-controller$" "$T/legacy_ovn_refresh_unconfined_restarts/log" && grep -q "^kill -9 999999$" "$T/legacy_ovn_refresh_unconfined_restarts/log"; then
    pass "P3-E legacy OVN refresh: legacy daemon is killed and units are restarted"
else
    fail "P3-E legacy OVN refresh: legacy replacement actions missing" "$(cat "$T/legacy_ovn_refresh_unconfined_restarts/log" 2>/dev/null)"
fi

run_u rmq_confined_dropin '
HAS_SYSTEMD=1
DEPLOY=([ROLE]=all-in-one)
export HAGISTACK_TEST_RABBITMQ_LIB_ROOT="$HAGISTACK_STATE/rmqlib"
export HAGISTACK_TEST_SYSTEMD_DIR="$HAGISTACK_STATE/systemd"
VER=4.4.2
rpm() {
  case "$*" in
    *"-q --qf"*"rabbitmq-server"*) printf "%s\\n" "$VER" ;;
    *) return 1 ;;
  esac
}
mkdir -p "$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.4.2/sbin"
printf "#!/bin/sh\\nexit 0\\n" > "$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.4.2/sbin/rabbitmq-server"
chmod +x "$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.4.2/sbin/rabbitmq-server"
rabbitmq_confined_unit
d="$HAGISTACK_TEST_SYSTEMD_DIR/rabbitmq-server.service.d/10-hagistack-exec.conf"
[ -f "$d" ] && grep -qx "ExecStart=$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.4.2/sbin/rabbitmq-server" "$d" && echo DROPIN_OK
[ "$(stat -c %a "$d")" = "644" ] && echo DROPIN_MODE_OK
rabbitmq_confined_unit
[ "$(grep -c "^daemon-reload" "$FAKE_LOG")" = "1" ] && echo DROPIN_IDEMPOTENT_OK
mkdir -p "$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.2.8/sbin"
printf "#!/bin/sh\\nexit 0\\n" > "$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.2.8/sbin/rabbitmq-server"
chmod +x "$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.2.8/sbin/rabbitmq-server"
VER=4.2.8
rabbitmq_confined_unit
grep -qx "ExecStart=$HAGISTACK_TEST_RABBITMQ_LIB_ROOT/rabbitmq_server-4.2.8/sbin/rabbitmq-server" "$d" && echo DROPIN_UPDATED_OK
[ "$(grep -c "^daemon-reload" "$FAKE_LOG")" = "2" ] && echo DROPIN_RELOADED_OK
'
check_ok "P3-E M-20: RabbitMQ unit drop-in runs the versioned rabbitmq_exec_t script" '^DROPIN_OK$'
check_ok "P3-E M-20: RabbitMQ drop-in is mode 0644" '^DROPIN_MODE_OK$'
check_ok "P3-E M-20: unchanged RabbitMQ drop-in is not rewritten" '^DROPIN_IDEMPOTENT_OK$'
check_ok "P3-E M-20: staged RabbitMQ version change updates the drop-in path" '^DROPIN_UPDATED_OK$'
check_ok "P3-E M-20: daemon-reload runs once per drop-in change" '^DROPIN_RELOADED_OK$'

run_u rmq_clean_active_connection '
rabbitmq_reachable() { return 0; }
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_connections "*) printf "conn1\\tguest\\t192.0.2.50\\n" ;;
    *" delete_queue "*|*" eval "*) echo "MUST_NOT_DELETE" >> "$FAKE_LOG" ;;
  esac
  return 0
}
rabbitmq_clean_legacy_queues
'
check_fail "P3-E M-23: legacy cleanup refuses while RabbitMQ client connections are active" 'active client connections'
if grep -q MUST_NOT_DELETE "$T/rmq_clean_active_connection/log"; then fail "P3-E M-23: cleanup deleted data despite active connection"; else pass "P3-E M-23: no deletion with active RabbitMQ connection"; fi

run_u rmq_clean_nonempty_queue '
rabbitmq_reachable() { return 0; }
rpm() { [ "$1" = "-q" ] && [ "$2" = "rabbitmq-server" ] && return 0; return 1; }
rabbitmqctl() {
  echo "rabbitmqctl $*" >> "$FAKE_LOG"
  case " $* " in
    *" list_connections "*) return 0 ;;
    *" list_queues "*)
      printf "name\\ttype\\tdurable\\tauto_delete\\tmessages\\n"
      printf "legacyq\\tclassic\\ttrue\\tfalse\\t3\\n" ;;
    *" delete_queue "*|*" eval "*) echo "MUST_NOT_DELETE" >> "$FAKE_LOG" ;;
  esac
  return 0
}
rabbitmq_clean_legacy_queues
'
check_fail "P3-E M-23: legacy queue with messages is never deleted" 'still holds 3 messages'
if grep -q MUST_NOT_DELETE "$T/rmq_clean_nonempty_queue/log"; then fail "P3-E M-23: nonempty queue deleted"; else pass "P3-E M-23: nonempty legacy queue preserved"; fi

run_u backup_verify_missing_rmq_data '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
seed_backup "$UPGRADE_DIR/backup-x"
rm -f "$UPGRADE_DIR/backup-x/rabbitmq-data.tar"
( cd "$UPGRADE_DIR/backup-x" && rm -f SHA256SUMS && sha256sum * > SHA256SUMS )
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
'
check_fail "P3-E M-23: backup verification refuses a missing RabbitMQ data archive" 'rabbitmq-data.tar is missing or empty'
run_u backup_verify_missing_meta '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
seed_backup "$UPGRADE_DIR/backup-x"
rm -f "$UPGRADE_DIR/backup-x/UPGRADE-BACKUP.txt"
( cd "$UPGRADE_DIR/backup-x" && rm -f SHA256SUMS && sha256sum * > SHA256SUMS )
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
'
check_fail "P3-E backup verification refuses a missing UPGRADE-BACKUP.txt" 'UPGRADE-BACKUP.txt is missing or empty'

run_u backup_verify_bad_meta '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
seed_backup "$UPGRADE_DIR/backup-x"
printf "FROM_SET=not-a-sha\nTO_SET=%s\n" "$TEST_NEW" > "$UPGRADE_DIR/backup-x/UPGRADE-BACKUP.txt"
( cd "$UPGRADE_DIR/backup-x" && rm -f SHA256SUMS && sha256sum * > SHA256SUMS )
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
'
check_fail "P3-E backup verification refuses malformed UPGRADE-BACKUP identity" 'has no FROM_SET identity'


run_u backup_verify_missing_cookie '
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\n" > "$HAGISTACK_ETC/deployment.env"
seed_backup "$UPGRADE_DIR/backup-x"
mkdir -p "$UPGRADE_DIR/backup-x/.rt/rabbitmq" && printf "nope\\n" > "$UPGRADE_DIR/backup-x/.rt/rabbitmq/data"
tar -cf "$UPGRADE_DIR/backup-x/rabbitmq-data.tar" -C "$UPGRADE_DIR/backup-x/.rt" rabbitmq
rm -rf "$UPGRADE_DIR/backup-x/.rt"
( cd "$UPGRADE_DIR/backup-x" && rm -f SHA256SUMS && sha256sum * > SHA256SUMS )
upgrade_backup_verify "$UPGRADE_DIR/backup-x" all-in-one
'
check_fail "P3-E M-23: backup verification requires .erlang.cookie in RabbitMQ data" 'does not contain .erlang.cookie'

run_u backup_active_rmq_refused '
UPGRADE_STATE=([FROM_SET]="$TEST_OLD" [TO_SET]="$TEST_NEW" [ROLE]=all-in-one)
DEPLOY=([ROLE]=all-in-one)
$SUDO install -d -p "$HAGISTACK_ETC"; printf "ROLE=all-in-one\\n" > "$HAGISTACK_ETC/deployment.env"
: > "$FAKE_SD_DIR/rabbitmq-server.active"
upgrade_backup
'
check_fail "P3-E M-23: upgrade backup refuses an active RabbitMQ during data capture" 'rabbitmq-server is still active during the upgrade backup'
if grep -q "^mariadb-dump" "$T/backup_active_rmq_refused/log"; then fail "P3-E M-23: DB dump ran despite active RabbitMQ"; else pass "P3-E M-23: no DB dump after active-RabbitMQ refusal"; fi

echo
echo "upgrade tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
