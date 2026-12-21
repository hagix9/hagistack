# Hagistack narrow OpenStack SELinux policy

`os-hagistack.cil` is loaded as part of the `openstack-selinux` RPM built by
`build-in-container.sh` into the Hagistack candidate RPM set. It is written for
this project (MIT) and is not RDO's EL6/EL7 policy.

The policy targets only gaps left by Rocky Linux 10.3 `selinux-policy-targeted`:

- WSGI vhosts (`httpd_t`) bind Keystone 5000, Nova 8774, Neutron 8775/9696
  and Placement 8778 (a private `hagistack_placement_port_t` port type).
- Keystone/Neutron/Nova/Placement private Python caches under
  `/var/lib/<service>/.cache` get `hagistack_wsgi_cache_t` by `filecon`; no
  write/create grant is made on the parent service state directories. The
  installer creates missing cache directories as the service user
  (0700) and relabels them before services use them; `httpd_t`, `nova_t` and
  `neutron_t` may use only the typed cache directories. The Neutron package
  units set `XDG_CACHE_HOME=/var/lib/neutron/.cache` and the neutron sudoers
  entry preserves it, so the rootwrap/privsep helper reads and writes the same
  private typed cache instead of `/root/.cache` (no `cache_home_t` access).
- Outbound HTTP/WSGI connections use explicit port rules for MariaDB,
  memcached, RabbitMQ and the OpenStack API ports. The broad
  `httpd_can_network_connect` boolean is not used (the installer sets it off).
- Glance API (`glance_api_t`) may connect to memcached (`memcache_port_t`).
- OVN (`ovn-ctl`, `ovn-northd`, `ovn-controller`, northbound/southbound
  `ovsdb-server`) runs in the official `openvswitch_t` domain via file
  contexts for its executables and `/etc/ovn`, `/var/lib/ovn`, `/run/ovn`,
  `/var/log/ovn` (using existing `openvswitch_*` types). The base policy does
  not label ports 6641/6642, so the module labels them `openvswitch_port_t`
  and allows `openvswitch_t` bind/connect, `httpd_t` connect (ovsdb-client in
  the Neutron WSGI process) and `neutron_t` connect. The installer creates
  `/etc/ovn` ahead of `ovn-ctl`, so no write grant on `/etc` is needed.
  During a 10.2→P3-E upgrade the confined OVN control script may scan
  `/proc/<pid>` for legacy processes still in `unconfined_service_t`; only
  directory `getattr` on those proc entries is granted (`openvswitch_t
  unconfined_service_t`).
- Neutron 2026.1 entrypoints (`neutron-rpc-server`, `neutron-periodic-workers`,
  `neutron-ovn-maintenance-worker`, `neutron-ovn-metadata-agent`) are labeled
  `neutron_exec_t`, so they run in the official `neutron_t` domain instead of
  `unconfined_service_t`. Real-node acceptance showed the narrow rules they
  need: the private `hagistack_wsgi_cache_t` cache, OVN/OVS database ports,
  read-only directory search on `/etc/httpd`, `/dev/shm` POSIX semaphores
  (`tmpfs_t` regular files, including `mmap` and `link`), the oslo.privsep
  Unix socket (`neutron_tmp_t`, `privsep.sock`), `execute_no_trans` on the
  `neutron_exec_t` rootwrap wrapper, CAP_DAC_OVERRIDE for the root-run
  rootwrap/privsep helper to reach the caller's 0700 `/tmp` directory,
  read/open of namespace descriptors under `/run/netns` (`nsfs_t` file) and
  `unmount` of that filesystem during namespace teardown.
- The OVN metadata proxy started by the metadata agent runs in the official
  `haproxy_t` domain inside the `ovnmeta-*` namespace. It needs
  CAP_DAC_OVERRIDE and read/write/create on `neutron_var_lib_t` directories,
  files and sockets to read its generated config, write its pidfile, and
  connect to the `neutron_t` `metadata_proxy` Unix socket
  (`unix_stream_socket connectto`). The metadata agent itself needs
  `process signal` on `haproxy_t` to stop/restart its proxy through the
  rootwrap kill helper; on service stop/reboot its sudo/rootwrap-daemon child
  can be reparented to PID 1 and needs the read-only `process getpgid` query on
  `init_t` (observed in P3-E reboot acceptance).
- RabbitMQ BEAM runs in the official `rabbitmq_t` domain: the installer writes
  a systemd drop-in whose `ExecStart` is the versioned
  `/usr/lib/rabbitmq/lib/rabbitmq_server-<ver>/sbin/rabbitmq-server` (already
  `rabbitmq_exec_t`). P3-E real-node acceptance showed BEAM needs executable
  memory, so the module adds the single narrow `(allow rabbitmq_t self
  (process (execmem)))` rule; `rabbitmq_t` receives no `dac_override` or
  `nsfs_t` grant.
- `virtlogd_t` creates, rotates and appends per-instance `console.log` under
  `/var/lib/nova` (`nova_var_lib_t`), which is owned by the `nova` user; the
  root daemon needs CAP_DAC_OVERRIDE to reach those nova-owned paths. P3-E
  real-node guest boot showed the denial without it. `virtqemud_t` manages
  per-instance disks under `nova_var_lib_t`. R3 M-28 removes the unauthenticated
  TCP OVSDB manager on 6640: neutron and nova connect through dedicated Unix
  sockets `/run/openvswitch/db-neutron.sock` (root:neutron) and
  `/run/openvswitch/db-nova.sock` (root:nova), mode 0660 (Unix socket connect
  requires write permission on the socket inode). The base quantum policy
  already gives `neutron_t` `openvswitch_stream_connect()` (Unix stream
  `connectto` + `sock_file` write on `openvswitch_var_run_t`); the CIL adds
  the same narrow pattern for `virtd_t` (nova-compute) only and has no
  `ovsdb_port_t` allow.
- `/usr/bin/nova-compute` is labeled `virtd_exec_t` by the stock Rocky 10.3
  policy, so nova-compute runs in `virtd_t`; nova-conductor and nova-scheduler
  run in `nova_t`. nova_t receives no extra OVSDB grant; virtd_t receives only
  the narrow OVSDB Unix socket pattern above.
- API services may read `/usr/sbin/iscsiadm` (os-brick import probe).

No `audit2allow` output is applied automatically. If the policy package is
absent or cannot load, the installer keeps the loud Permissive fallback; that
is not a supported production configuration. The acceptance node checks
classify AVCs before/after the recorded Enforcing start and verify the actual
process domains for RabbitMQ, OVN, OVS, Neutron, Nova (nova_t for conductor and
scheduler, virtd_t for compute), Glance, Keystone, Placement, haproxy and
libvirt/virtqemud/virtlogd.
