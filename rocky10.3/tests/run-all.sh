#!/usr/bin/env bash
# Run every Rocky test suite that needs no OpenStack and no network:
#   tests/test-env-file.sh            hagistack.env reader and option precedence
#   tests/test-rpm-source.sh          RPM sources, verification, guards
#   tests/test-build-in-container.sh  pass control of the source build
#   tests/test-build-rpms-staging.sh  sources re-staged before every rpmbuild
#   tests/test-build-own.sh           own packaging: our names excluded from every other repository, retries, origin checks
#   tests/test-ovs-system-id.sh       the OVN chassis name survives a restart of ovsdb-server
#   tests/test-compute-node.sh        compute preflight ports, management MTU, compute-secrets, per-node values
#   tests/test-r3r1-hardening.sh      R3-R1: metadata proxy re-confinement, OVN NB socket, nova-api lock_path
#   tests/test-r3r2-sb-tls.sh         R3-R2: OVN southbound TLS + RBAC, chassis certificates, compute-secrets --node
#   spec-adapt/test_adapt.py          spec adaptation rules and licensing
#   tests/test_release_check.py       release generator's notice and logo checks (stub rpm)
#   packaging/test_genspec.py         package definitions and spec generation
#   packaging/branding/test_branding.py  dashboard images: reproducible, shapes only
#   tests/test_rpm_signature.py       fail-closed RPM signature verifier (mock gpg/rpm)
#   tests/test_rpm_verification_helpers.py  M-10 tree/repodata/tar/external helpers
#   tests/test_external_deps.py       pinned external-deps.lock checks
#   tests/test_ovs_candidate.py       OVS 3.5.5 candidate manifest/patch checks
#   tests/test_selinux_policy.py      narrow openstack-selinux policy source/build checks
#   tests/test_cursive_compat.py      M-13 cursive cryptography 49 definition checks
#   tests/test_cursive_compat_real.py M-13 real cursive signature tests (when installed)
#   tests/test-rpm-signature-real.sh  real gpg/rpm signed/unsigned/expired tests (needs gpg, rpm-sign, createrepo_c)
#
#   bash rocky10.3/tests/run-all.sh
#
# Run it from a full checkout: test_adapt.py's licensing tests read the
# repository-root LICENSE and READMEs, and fail (by design) on a copy of
# rocky10.3/ alone. Needs Rocky/EL 10 with rpm-build, createrepo_c, python3.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
rc=0
for t in test-env-file.sh test-rpm-source.sh test-build-in-container.sh test-build-rpms-staging.sh test-build-own.sh test-ovs-system-id.sh test-compute-node.sh test-r3r1-hardening.sh test-r3r2-sb-tls.sh test-upgrade.sh test-rpm-signature-real.sh; do
    echo "######## $t"
    bash "$HERE/$t" || rc=1
done
echo "######## spec-adapt/test_adapt.py"
( cd "$HERE/../spec-adapt" && python3 -m unittest -v test_adapt ) || rc=1
for t in tests/test_release_check.py packaging/test_genspec.py packaging/branding/test_branding.py tests/test_rpm_signature.py tests/test_rpm_verification_helpers.py tests/test_external_deps.py tests/test_ovs_candidate.py tests/test_selinux_policy.py tests/test_cursive_compat.py tests/test_cursive_compat_real.py; do
    echo "######## $t"
    python3 -B -I "$HERE/../$t" || rc=1
done
echo
[ "$rc" -eq 0 ] && echo "ALL SUITES PASSED" || echo "AT LEAST ONE SUITE FAILED"
exit "$rc"
