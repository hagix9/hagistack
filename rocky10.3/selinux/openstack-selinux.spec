# Hagistack-owned narrow SELinux policy for the OpenStack services this tree
# installs on Rocky Linux 10.3. Written for this project (MIT); it does not
# reuse RDO's EL6/EL7 openstack-selinux spec or modules.
Name:           openstack-selinux
Version:        1.0.0
Release:        5.hagistack%{?dist}
Summary:        Narrow SELinux policy for Hagistack OpenStack services on EL10
License:        MIT
URL:            https://github.com/hagix9/hagistack
Source0:        os-hagistack.cil
Source1:        HAGISTACK-LICENSE
BuildArch:      noarch
Requires:       policycoreutils
Requires:       selinux-policy-targeted

%description
Narrow SELinux policy additions for the OpenStack 2026.1 services deployed by
Hagistack on Rocky Linux 10.3. It covers only paths and ports the stock
targeted policy does not: WSGI API listener ports, private WSGI Python caches,
explicit outbound API/DB/broker ports (no broad httpd_can_network_connect
boolean), Glance's memcache connection, OVN confinement in the official
openvswitch_t domain, OVN database ports 6641/6642, Neutron 2026.1 entrypoints in
neutron_t (including its private cache, /dev/shm semaphores, rootwrap/privsep
socket and wrapper execution, CAP_DAC_OVERRIDE for the root-run helper, and
namespace descriptor access/unmount), the OVN metadata proxy haproxy in
haproxy_t, virtlogd's Nova console log (with the required CAP_DAC_OVERRIDE for
nova-owned paths), virtqemud's nova_var_lib_t disk operations, the OVS local
restricted OVSDB Unix sockets for neutron/nova (no TCP 6640, mode 0660), the
OVN northbound Unix socket for the Neutron API, nova-api's private lock
directory (nova_api_lock_t), and read-only probes performed by imported os-brick
code. RabbitMQ runs in the official rabbitmq_t domain via a versioned ExecStart
drop-in; the only extra RabbitMQ permission is BEAM's required process execmem.
It does not disable SELinux, define permissive domains, grant broad unconfined
access, or use audit2allow-generated rules.

%prep

%build

%install
install -d %{buildroot}%{_datadir}/selinux/packages
install -m 0644 %{SOURCE0} %{buildroot}%{_datadir}/selinux/packages/os-hagistack.cil
install -d %{buildroot}%{_datadir}/licenses/%{name}
install -m 0644 %{SOURCE1} %{buildroot}%{_datadir}/licenses/%{name}/HAGISTACK-LICENSE

%check
test -s %{SOURCE0}
grep -q '^(type hagistack_wsgi_cache_t)$' %{SOURCE0}
grep -q '^(portcon tcp 8778 ' %{SOURCE0}
grep -q '^(allow glance_api_t memcache_port_t ' %{SOURCE0}
grep -q '^(allow httpd_t mysqld_port_t (tcp_socket (name_connect)))$' %{SOURCE0}
grep -q '^(allow httpd_t amqp_port_t (tcp_socket (name_connect)))$' %{SOURCE0}
grep -q '^(portcon tcp 6641 ' %{SOURCE0}
grep -q '^(portcon tcp 6642 ' %{SOURCE0}
grep -q '^(allow virtd_t openvswitch_t (unix_stream_socket (connectto)))$' %{SOURCE0}
grep -q '^(allow virtd_t openvswitch_var_run_t (sock_file (getattr write open append)))$' %{SOURCE0}
grep -q '^(allow initrc_t openvswitch_var_run_t (sock_file (getattr setattr)))$' %{SOURCE0}
! grep -qE '^\(allow .* ovsdb_port_t ' %{SOURCE0}
grep -q '^(allow neutron_t hagistack_wsgi_cache_t ' %{SOURCE0}
grep -q '^(allow neutron_t tmpfs_t ' %{SOURCE0}
grep -q '^(allow neutron_t neutron_tmp_t (sock_file ' %{SOURCE0}
grep -q '^(allow neutron_t neutron_exec_t (file (execute execute_no_trans ' %{SOURCE0}
grep -q '^(allow neutron_t self (capability (dac_override)))$' %{SOURCE0}
grep -q '^(allow neutron_t nsfs_t (file (getattr open read)))$' %{SOURCE0}
grep -q '^(allow neutron_t nsfs_t (filesystem (unmount)))$' %{SOURCE0}
grep -q '^(allow haproxy_t self (capability (dac_override)))$' %{SOURCE0}
grep -q '^(allow haproxy_t neutron_var_lib_t (dir ' %{SOURCE0}
grep -q '^(allow haproxy_t neutron_var_lib_t (file ' %{SOURCE0}
grep -q '^(allow haproxy_t neutron_var_lib_t (sock_file ' %{SOURCE0}
grep -q '^(allow haproxy_t neutron_t (unix_stream_socket (connectto)))$' %{SOURCE0}
grep -q '^(allow neutron_t haproxy_t (process (signal)))$' %{SOURCE0}
grep -q '^(allow neutron_t init_t (process (getpgid)))$' %{SOURCE0}
grep -q '^(allow openvswitch_t unconfined_service_t (dir (getattr)))$' %{SOURCE0}
grep -q '^(allow virtlogd_t self (capability (dac_override)))$' %{SOURCE0}
grep -q '^(allow rabbitmq_t self (process (execmem)))$' %{SOURCE0}
grep -q '^(filecon "/usr/share/ovn/scripts/ovn-ctl" ' %{SOURCE0}
grep -q '^(filecon "/usr/bin/ovn-northd" ' %{SOURCE0}
grep -q '^(filecon "/usr/bin/ovn-controller" ' %{SOURCE0}
grep -q '^(filecon "/usr/bin/neutron-rpc-server" ' %{SOURCE0}
grep -q '^(allow virtqemud_t nova_var_lib_t ' %{SOURCE0}
grep -q '^(allow nova_t hagistack_wsgi_cache_t ' %{SOURCE0}
! grep -q 'httpd_can_network_connect' %{SOURCE0}
[ "$(grep -c 'execmem' %{SOURCE0})" -eq 1 ]
[ "$(grep -cE '^\(allow rabbitmq_t ' %{SOURCE0})" -eq 1 ]
# Only the three narrow self-capability rules may grant dac_override.
[ "$(grep -cE '^\(allow [a-z_]+ self \(capability \(dac_override\)\)\)$' %{SOURCE0})" -eq 3 ]
[ "$(grep -cE '^\(allow [a-z_]+ self \(capability \(' %{SOURCE0})" -eq 3 ]
[ "$(grep -cE '^\(allow [a-z_]+ nsfs_t ' %{SOURCE0})" -eq 2 ]
! grep -qE '^\(allow [a-z_]+ cache_home_t ' %{SOURCE0}
! grep -qE '^\((allow|typeattributeset)[^)]*(unconfined_t|kernel_t)' %{SOURCE0}
! grep -q 'permissive' %{SOURCE0}
! grep -qE '\(allow httpd_t (keystone_var_lib_t|neutron_var_lib_t|nova_var_lib_t) ' %{SOURCE0}
# R3-R1: nova-api lock directory type and the OVN NB Unix socket for httpd_t.
grep -q '^(type nova_api_lock_t)$' %{SOURCE0}
grep -q '^(filecon "/var/lib/nova/api-lock(/.\*)?" any (system_u object_r nova_api_lock_t ' %{SOURCE0}
grep -q '^(allow httpd_t nova_api_lock_t (file (getattr open read write create append lock unlink ioctl)))$' %{SOURCE0}
grep -q '^(allowx httpd_t nova_api_lock_t (ioctl file (0x5401)))$' %{SOURCE0}
[ "$(grep -c '^(allowx ' %{SOURCE0})" -eq 1 ]
grep -q '^(allow httpd_t openvswitch_t (unix_stream_socket (connectto)))$' %{SOURCE0}
[ "$(grep -cE '^\(allow [a-z_]+ nova_api_lock_t ' %{SOURCE0})" -eq 2 ]

%post
if [ -x /usr/sbin/semodule ]; then
    /usr/sbin/semodule -i %{_datadir}/selinux/packages/os-hagistack.cil || exit 1
fi
for d in /var/lib/keystone/.cache /var/lib/neutron/.cache /var/lib/nova/.cache /var/lib/placement/.cache /var/lib/nova/api-lock; do
    if [ -d "$d" ]; then
        [ -x /usr/sbin/restorecon ] || exit 1
        /usr/sbin/restorecon -R "$d" >/dev/null 2>&1 || exit 1
    fi
done
for d in /var/lib/ovn /run/ovn /var/log/ovn /etc/ovn; do
    if [ -d "$d" ]; then
        [ -x /usr/sbin/restorecon ] || exit 1
        /usr/sbin/restorecon -R "$d" >/dev/null 2>&1 || exit 1
    fi
done
for f in /usr/share/ovn/scripts/ovn-ctl /usr/bin/ovn-northd /usr/bin/ovn-controller \
         /usr/bin/neutron-rpc-server /usr/bin/neutron-periodic-workers \
         /usr/bin/neutron-ovn-maintenance-worker /usr/bin/neutron-ovn-metadata-agent; do
    if [ -e "$f" ]; then
        [ -x /usr/sbin/restorecon ] || exit 1
        /usr/sbin/restorecon "$f" >/dev/null 2>&1 || exit 1
    fi
done
exit 0

%preun
if [ "$1" -eq 0 ] && [ -x /usr/sbin/semodule ]; then
    /usr/sbin/semodule -r os-hagistack >/dev/null 2>&1 || :
fi
exit 0

%files
%dir %{_datadir}/selinux/packages
%{_datadir}/selinux/packages/os-hagistack.cil
%license %{_datadir}/licenses/%{name}/HAGISTACK-LICENSE

%changelog
* Mon Dec 21 2026 Hagistack P3-E-R3-R1 <hagistack@example.invalid> - 1.0.0-5.hagistack
- httpd_t may use only ioctl TCGETS (0x5401, Python's isatty probe on open)
  on nova_api_lock_t files (allowx); 1.0.0-4 logged 3 Enforcing AVCs for it.
* Mon Dec 21 2026 Hagistack P3-E-R3-R1 <hagistack@example.invalid> - 1.0.0-4.hagistack
- R3-R1 F-R3-RESUME-1: new type nova_api_lock_t for /var/lib/nova/api-lock,
  the private oslo.concurrency lock_path of nova-api under httpd; httpd_t
  may create/lock files only there (no write on nova_var_lib_t). Fixes HTTP
  500 on console output and every other RPC call made by nova-api.
- R3-R1 OVN NB: httpd_t (Neutron API) may connect to the OVN northbound
  database through the dedicated Unix socket /run/ovn/ovnnb-neutron.sock.
* Sun Dec 20 2026 Hagistack P3-E-R3 <hagistack@example.invalid> - 1.0.0-3.hagistack
- R3 M-28: remove the unauthenticated OVSDB TCP 6640 allows and grant
  virtd_t (nova-compute os-vif) the narrow Unix stream connectto/sock_file
  permissions for the restricted OVSDB Unix sockets (root:neutron / root:nova,
  mode 0660); neutron_t uses the base openvswitch_stream_connect() grant.
* Sun Dec 20 2026 Hagistack P3-E <hagistack@example.invalid> - 1.0.0-2.hagistack
- Minimize WSGI cache grants (only the private cache type), replace
  httpd_can_network_connect with explicit port rules, confine OVN in
  openvswitch_t (including 6641/6642), Neutron 2026.1 entrypoints in
  neutron_t and the OVN metadata proxy in haproxy_t; add the narrow
  dac_override/nsfs_t rules observed on real Enforcing guest/metadata/proxy
  paths, and keep RabbitMQ's only extra grant as process execmem.
* Sat Dec 19 2026 Hagistack P3-D <hagistack@example.invalid> - 1.0.0-1.hagistack
- Initial narrow EL10 policy module for Hagistack OpenStack services.
