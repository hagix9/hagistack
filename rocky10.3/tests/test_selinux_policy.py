#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Static checks for the Hagistack own openstack-selinux policy (P3-D/P3-E).

The policy is intentionally narrow and MIT-licensed. Runtime Enforcing
behaviour and real process domains are verified by the Rocky Linux 10.3
acceptance runs; these static checks keep the source, build wiring and product
use consistent with the least-privilege design (P3-E M-18..M-20).
"""
import re
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SEL = ROOT / "selinux"
CIL = SEL / "os-hagistack.cil"
SPEC = SEL / "openstack-selinux.spec"


class SelinuxPolicyTests(unittest.TestCase):
    def test_policy_source_exists_and_is_narrow(self):
        text = CIL.read_text(encoding="utf-8")
        for needle in (
            "(type hagistack_wsgi_cache_t)",
            '(filecon "/var/lib/keystone/\\.cache(/.*)?" any',
            '(filecon "/var/lib/neutron/\\.cache(/.*)?" any',
            '(filecon "/var/lib/nova/\\.cache(/.*)?" any',
            '(filecon "/var/lib/placement/\\.cache(/.*)?" any',
            "(portcon tcp 8778 (system_u object_r hagistack_placement_port_t ((s0) (s0))))",
            "(allow httpd_t hagistack_placement_port_t (tcp_socket (name_bind)))",
            # Explicit outbound port rules replace the broad boolean.
            "(allow httpd_t mysqld_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t memcache_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t amqp_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t commplex_main_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t glance_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t osapi_compute_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t neutron_port_t (tcp_socket (name_connect)))",
            "(allow httpd_t hagistack_placement_port_t (tcp_socket (name_connect)))",
            "(allow glance_api_t memcache_port_t (tcp_socket (name_connect)))",
            "(allow virtlogd_t nova_var_lib_t (file",
            "(portcon tcp 6641 (system_u object_r openvswitch_port_t ((s0) (s0))))",
            "(portcon tcp 6642 (system_u object_r openvswitch_port_t ((s0) (s0))))",
            "(allow openvswitch_t openvswitch_port_t (tcp_socket (name_bind name_connect)))",
            "(allow openvswitch_t unconfined_service_t (dir (getattr)))",
            "(allow httpd_t openvswitch_port_t (tcp_socket (name_connect)))",
            "(allow neutron_t openvswitch_port_t (tcp_socket (name_connect)))",
            "(allow virtd_t openvswitch_t (unix_stream_socket (connectto)))",
            "(allow virtd_t openvswitch_var_run_t (dir (search)))",
            "(allow virtd_t openvswitch_var_run_t (sock_file (getattr write open append)))",
            "(allow initrc_t openvswitch_var_run_t (dir (search getattr)))",
            "(allow initrc_t openvswitch_var_run_t (sock_file (getattr setattr)))",
            "(allow rabbitmq_t self (process (execmem)))",
            "(allow neutron_t hagistack_wsgi_cache_t (dir",
            "(allow neutron_t httpd_config_t (dir (search)))",
            "(allow neutron_t tmpfs_t (file (create open getattr read write map link unlink)))",
            "(allow neutron_t neutron_tmp_t (sock_file (create open getattr setattr read write unlink)))",
            "(allow neutron_t neutron_exec_t (file (execute execute_no_trans getattr open read map)))",
            "(allow neutron_t self (capability (dac_override)))",
            "(allow neutron_t nsfs_t (file (getattr open read)))",
            "(allow neutron_t nsfs_t (filesystem (unmount)))",
            "(allow haproxy_t self (capability (dac_override)))",
            "(allow haproxy_t neutron_var_lib_t (dir (search getattr open read write add_name remove_name create)))",
            "(allow haproxy_t neutron_var_lib_t (file (getattr open read write create ioctl unlink)))",
            "(allow haproxy_t neutron_var_lib_t (sock_file (getattr open read write ioctl)))",
            "(allow haproxy_t neutron_t (unix_stream_socket (connectto)))",
            "(allow neutron_t haproxy_t (process (signal)))",
            "(allow neutron_t init_t (process (getpgid)))",
            "(allow virtlogd_t self (capability (dac_override)))",
            "(allow nova_t hagistack_wsgi_cache_t (dir",
            "(allow virtqemud_t nova_var_lib_t (file",
            # Official openvswitch_t / neutron_t confinement via file contexts.
            '(filecon "/usr/share/ovn/scripts/ovn-ctl" file',
            '(filecon "/usr/bin/ovn-northd" file',
            '(filecon "/usr/bin/ovn-controller" file',
            '(filecon "/var/lib/ovn(/.*)?" any',
            '(filecon "/run/ovn(/.*)?" any',
            '(filecon "/var/log/ovn(/.*)?" any',
            '(filecon "/etc/ovn(/.*)?" any',
            '(filecon "/usr/bin/neutron-rpc-server" file',
            '(filecon "/usr/bin/neutron-periodic-workers" file',
            '(filecon "/usr/bin/neutron-ovn-maintenance-worker" file',
            '(filecon "/usr/bin/neutron-ovn-metadata-agent" file',
        ):
            self.assertIn(needle, text)
        # No broad boolean, no blanket domains, no permissive declaration, no
        # directory transitions, and no cross-user cache access.
        code = "\n".join(l for l in text.splitlines() if not l.lstrip().startswith(";"))
        for forbidden in (
            "httpd_can_network_connect", "unconfined_t",
            "kernel_t", "permissive", "typetransition httpd_t",
            "(allow httpd_t keystone_var_lib_t",
            "(allow httpd_t neutron_var_lib_t", "(allow httpd_t nova_var_lib_t",
            "(allow httpd_t unreserved_port_t", "cache_home_t", "ovsdb_port_t",
        ):
            self.assertNotIn(forbidden, code)
        # The only RabbitMQ grant is BEAM's required process execmem (one line).
        self.assertEqual(len(re.findall(r"^\(allow rabbitmq_t ", code, re.M)), 1)
        # dac_override is allowed only for the three root-run helpers, and no
        # other capability is granted.
        cap_lines = re.findall(r"^\(allow (\S+) self \(capability \(([^)]+)\)\)\)$", code, re.M)
        self.assertEqual(cap_lines, [
            ("virtlogd_t", "dac_override"),
            ("neutron_t", "dac_override"),
            ("haproxy_t", "dac_override"),
        ])
        self.assertEqual(len(re.findall(r"^\(allow .*\(capability ", code, re.M)), 3)
        # nsfs_t is used only by neutron_t for namespace descriptors/teardown.
        nsfs = re.findall(r"^\(allow (\S+) nsfs_t ", code, re.M)
        self.assertEqual(nsfs, ["neutron_t", "neutron_t"])
        self.assertEqual(re.findall(r"^\(allow (\S+) init_t \(process \(([^)]+)\)\)\)$", code, re.M),
                         [("neutron_t", "getpgid")])
        self.assertEqual(re.findall(r"^\(allow (\S+) unconfined_service_t ", code, re.M),
                         ["openvswitch_t"])
        self.assertEqual(code.count("unconfined_service_t"), 1)

    def test_neutron_privsep_uses_private_typed_cache_not_root_home(self):
        # The rootwrap/privsep helper runs as uid 0 in neutron_t; XDG_CACHE_HOME
        # must survive sudo so stevedore uses /var/lib/neutron/.cache
        # (hagistack_wsgi_cache_t) instead of reading /root/.cache.
        pkg = ROOT / "packaging/files/openstack-neutron"
        sudoers = (pkg / "openstack-neutron.sudoers").read_text(encoding="utf-8")
        self.assertIn('Defaults:neutron env_keep += "XDG_CACHE_HOME"', sudoers)
        units = sorted(pkg.glob("neutron-*.service"))
        self.assertGreaterEqual(len(units), 1)
        for unit in units:
            text = unit.read_text(encoding="utf-8")
            self.assertIn("Environment=XDG_CACHE_HOME=/var/lib/neutron/.cache", text, unit.name)

    def test_nova_api_lock_type_is_private_and_narrow(self):
        # R3-R1 F-R3-RESUME-1: httpd_t (nova-api) may lock files only in its
        # own directory type; it still gets no write on nova_var_lib_t.
        code = "\n".join(l for l in CIL.read_text(encoding="utf-8").splitlines()
                         if not l.lstrip().startswith(";"))
        self.assertIn("(type nova_api_lock_t)", code)
        self.assertIn('(filecon "/var/lib/nova/api-lock(/.*)?" any (system_u object_r nova_api_lock_t ((s0) (s0))))', code)
        self.assertEqual(re.findall(r"^\(allow (\S+) nova_api_lock_t \((\w+) \(([^)]+)\)\)\)$", code, re.M), [
            ("httpd_t", "dir", "getattr open read search write add_name remove_name"),
            ("httpd_t", "file", "getattr open read write create append lock unlink ioctl"),
        ])
        # ioctl is restricted to TCGETS by the only allowx rule in the policy.
        self.assertEqual(re.findall(r"^\(allowx .*$", code, re.M),
                         ["(allowx httpd_t nova_api_lock_t (ioctl file (0x5401)))"])
        self.assertNotRegex(code, r"\(allow httpd_t nova_var_lib_t ")
        self.assertNotRegex(code, r"\(allow httpd_t \S+ \(file \([^)]*\b(execute|relabelto|setattr)\b")
        # The OVN NB Unix socket is the only new httpd_t -> openvswitch grant.
        self.assertEqual(re.findall(r"^\(allow httpd_t openvswitch_t (.*)$", code, re.M),
                         ["(unix_stream_socket (connectto)))"])

    def test_spec_builds_mit_licensed_policy_package(self):
        spec = SPEC.read_text(encoding="utf-8")
        for line in (
            "Name:           openstack-selinux",
            "Version:        1.0.0",
            "Release:        5.hagistack%{?dist}",
            "License:        MIT",
            "Source0:        os-hagistack.cil",
            "Source1:        HAGISTACK-LICENSE",
            "BuildArch:      noarch",
            "Requires:       policycoreutils",
            "Requires:       selinux-policy-targeted",
        ):
            self.assertIn(line, spec)
        check = spec.split("%check\n", 1)[1].split("%post\n", 1)[0]
        self.assertIn("grep -q", check)
        for needle in (
            "httpd_can_network_connect", "execmem", "dac_override",
            "ovn-ctl", "ovn-northd", "ovn-controller", "neutron-rpc-server",
            "mysqld_port_t", "amqp_port_t", "portcon tcp 6642",
            "virtd_t openvswitch_t (unix_stream_socket (connectto))",
            "virtd_t openvswitch_var_run_t (sock_file (getattr write open append))",
            "initrc_t openvswitch_var_run_t (sock_file (getattr setattr))",
            "rabbitmq_t self (process (execmem))",
            "neutron_t nsfs_t", "haproxy_t neutron_var_lib_t",
            "haproxy_t (process (signal))", "init_t (process (getpgid))",
            "unix_stream_socket (connectto)", "dac_override", "nsfs_t",
        ):
            self.assertIn(needle, check)
        post = spec.split("%post\n", 1)[1].split("%preun\n", 1)[0]
        self.assertIn("/usr/sbin/semodule -i", post)
        self.assertIn("os-hagistack.cil", post)
        self.assertIn("restorecon -R", post)
        for p in ("/var/lib/ovn", "/run/ovn", "/var/log/ovn", "/etc/ovn"):
            self.assertIn(p, post)

    def test_build_container_builds_policy_rpm_and_counts_it(self):
        bic = (ROOT / "build-in-container.sh").read_text(encoding="utf-8")
        self.assertIn("build_selinux_policy()", bic)
        self.assertIn("$sel/openstack-selinux.spec", bic)
        self.assertIn("os-hagistack.cil", bic)
        self.assertIn("EXPECTED_COUNT=$((EXPECTED_COUNT + 1))", bic.split("build_selinux_policy()", 1)[1])
        self.assertIn("build_selinux_policy\ncollect_result", bic)
        # NB-12: the cosmetic helper that the P3-D initial build log missed is
        # defined in the builder script, and the P3-E build log has no error.
        self.assertIn("ok(){ printf '  ok    %s\\n' \"$*\"; }", bic)

    def test_product_installs_verifies_and_enforces_policy(self):
        hs = (ROOT / "hagistack").read_text(encoding="utf-8")
        sel = hs.split("phase_selinux() {", 1)[1].split("# service helpers", 1)[0]
        for needle in (
            "openstack-selinux",
            "os-hagistack",
            "httpd_can_network_connect off",
            'httpd_can_network_connect=off',
            "setenforce 1",
            "SELINUX=enforcing",
            "_selinux_persist_enforcing",
            '_selinux_record "policy-installed"',
            "selinux-enforcing-since",
            "selinux_relabel_ovn_and_neutron_files",
        ):
            self.assertIn(needle, sel)
        # Existing installs/upgrades with the package present re-verify it
        # instead of falling through to Permissive.
        self.assertIn("rpm -q openstack-selinux", sel)
        # The narrow boolean is deliberately kept off; no broad allow is used.
        self.assertNotIn("httpd_can_network_connect on", hs)
        # WSGI cache dirs are relabeled when the policy is loaded, before
        # httpd starts (httpd_reload) and after compute units start; the
        # caches are created by service-user management commands (unconfined_t)
        # so filecon alone does not label them in time.
        self.assertIn("selinux_relabel_wsgi_caches() {", hs)
        relabel_body = hs.split("selinux_relabel_wsgi_caches() {", 1)[1].split("\n}\n", 1)[0]
        self.assertIn('install -d', relabel_body)
        self.assertIn('/var/lib/$u/.cache', relabel_body)
        self.assertIn('selinux_relabel_ovn_and_neutron_files() {', hs)
        ovn_relabel = hs.split("selinux_relabel_ovn_and_neutron_files() {", 1)[1].split("\n}\n", 1)[0]
        self.assertIn('/etc/ovn', ovn_relabel)
        self.assertIn('install -d', ovn_relabel)
        # Horizon's early package start may create .secret_key_store as root;
        # the horizon phase makes the writable state directory apache-owned.
        hz = hs.split("phase_horizon() {", 1)[1].split("phase_bootstrap_resources() {", 1)[0]
        self.assertIn('chown -R apache:apache /var/lib/openstack-dashboard', hz)
        reload_body = hs.split("httpd_reload() {", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("selinux_relabel_wsgi_caches", reload_body)
        nc = hs.split("phase_nova_compute() {", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("selinux_relabel_wsgi_caches", nc)
        # OVS/OVN/Neutron labels come from the own policy package; relabel
        # after fresh package install, before OVN/Neutron start, and after an
        # upgrade that installs the policy package later than base packages.
        self.assertIn("selinux_relabel_ovs_files() {", hs)
        self.assertIn("selinux_relabel_ovn_and_neutron_files() {", hs)
        self.assertIn("selinux_relabel_ovs_files", hs.split("phase_packages() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("selinux_relabel_ovn_and_neutron_files", hs.split("phase_packages() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("selinux_relabel_ovn_and_neutron_files", hs.split("phase_ovn() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("selinux_relabel_ovn_and_neutron_files", hs.split("phase_neutron() {", 1)[1].split("\n}\n", 1)[0])
        uip = hs.split("upgrade_install_packages() {", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("selinux_relabel_ovs_files", uip)
        self.assertIn("selinux_relabel_ovn_and_neutron_files", uip)
        self.assertIn("upgrade_role_packages", uip)
        # Upgrade calls the SELinux phase for both controller and compute.
        body = hs.split("upgrade_apply_config() {", 1)[1].split("upgrade_verify_health()", 1)[0]
        self.assertEqual(body.count("phase_selinux"), 2)

    def test_rabbitmq_runs_in_official_confined_domain(self):
        hs = (ROOT / "hagistack").read_text(encoding="utf-8")
        cu = hs.split("rabbitmq_confined_unit() {", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("rabbitmq-server.service.d/10-hagistack-exec.conf", cu)
        self.assertIn("ExecStart=$real", cu)
        self.assertIn("/sbin/rabbitmq-server", cu)
        self.assertIn("systemctl daemon-reload", cu)
        self.assertIn("chmod 0644", cu)
        # Called before every RabbitMQ start path (fresh, stop-services
        # capture, post-backup flag step, staged migration and final resume).
        self.assertIn("rabbitmq_confined_unit", hs.split("phase_rabbitmq() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("rabbitmq_confined_unit", hs.split("upgrade_stop_services() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("rabbitmq_confined_unit", hs.split("rabbitmq_start_for_migration() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("rabbitmq_confined_unit", hs.split("upgrade_rabbitmq_migrate_runtime() {", 1)[1].split("\n}\n", 1)[0])
        self.assertIn("rabbitmq_confined_unit", hs.split("upgrade_rabbitmq_enable_flags_after_backup() {", 1)[1].split("\n}\n", 1)[0])

    def test_single_documented_boolean_and_no_audit2allow_automation(self):
        txt = (ROOT / "hagistack").read_text(encoding="utf-8")
        # Product must not invoke audit2allow or semanage at deployment time.
        self.assertNotIn("audit2allow", txt)
        self.assertNotIn("semanage ", txt)


if __name__ == "__main__":
    unittest.main()
