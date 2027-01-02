# Patroni / Citus

By default, deploys one Docker host with three etcd members, a three-node
Citus coordinator group and two two-node worker groups. Applications connect
through PgBouncer and HAProxy to the current coordinator primary. Ansible
renders Compose from [`docker-compose.yml.j2`](../../templates/patroni/docker-compose.yml.j2).

## Host mới

1. Add `patroni` to the target host's `vault_services`. Use the
   [example group variables](../../inventories/example/group_vars/all/main.yml)
   and [Vault keys](../../inventories/example/group_vars/all/vault.example.yml)
   as a starting point for your private inventory. Set the actual secrets in
   Vault. Keep `patroni_pgbackrest_timers: false` until the initial backups are
   complete. Set any [small-host overrides](#small-shared-hosts) before bootstrap.
2. Set a **unique `patroni_pgbackrest_repo_path` for each cluster**. Never
   point two clusters at the same repository path and stanzas, even if they
   share an S3 bucket. Set `patroni_pgbackrest_repo_s3_bucket`,
   `patroni_pgbackrest_repo_s3_endpoint` (without `https://`), and
   `patroni_pgbackrest_repo_s3_region`. For Backblaze B2, use a private bucket,
   a bucket-scoped application key, `path` URI style, and the **Keep only the
   last version** lifecycle policy so expired backups free space.
3. Use the default image, `anvu69/patroni-citus:4.1.3-pgbr`, which includes
   PostgreSQL 17, Citus and pgBackRest. To build it yourself, run this from a
   checkout of the [anvu69/patroni `citus-prod` branch](https://github.com/anvu69/patroni/tree/citus-prod):

   ```sh
   docker build -f Dockerfile.citus -t anvu69/patroni-citus:4.1.3-pgbr .
   ```

   For an image built directly on the target Docker host, set
   `patroni_compose_pull: false` and ensure the PgBouncer image is also present.
   Deploy from the repository root, limiting the run to the new host:

   ```sh
   ansible-playbook -i inventories/prod install-patroni.yml -l <host>
   ```

4. On the Docker host, run `patronictl list` and wait for a leader in each
   Citus group (`0`, `1`, `2`):

   ```sh
   docker exec -u postgres citus-coord1 patronictl -c /etc/patroni list
   ```

5. Render the backup config and host command without restarting Compose:

   ```sh
   ansible-playbook -i inventories/prod install-patroni-pgbackrest.yml -l <host>
   ```

6. On the Docker host, create the stanzas, check WAL archiving, and complete
   the first full backup for all three groups. Initialize the stanzas promptly:
   PostgreSQL retains unarchived WAL when the repository is unavailable.

   ```sh
   (
     for group in coord worker1 worker2; do
       pgbackrest-citus stanza-create "$group" || exit 1
     done
     for group in coord worker1 worker2; do
       pgbackrest-citus check "$group" || exit 1
     done
     for group in worker1 worker2 coord; do
       pgbackrest-citus backup "$group" full || exit 1
     done
   )
   ```

7. After all three full backups succeed, set `patroni_pgbackrest_timers: true`
   **only for the new host**, then rerun
   `install-patroni-pgbackrest.yml -l <host>` with the same inventory. Check
   `systemctl list-timers pgbackrest-full.timer pgbackrest-diff.timer` on that
   host. The defaults are full on Sundays and differential Monday–Saturday,
   both at 03:00 `Asia/Ho_Chi_Minh`.

   Optionally create a Better Stack Uptime heartbeat for this host with a
   one-day period and a few hours of grace. With `curl` installed on the host,
   set `patroni_pgbackrest_heartbeat_url` from Vault. After all three groups
   have run, the backup service sends a GET to the URL on success or to
   `<url>/fail` if any backup failed. Ping failures do not change the
   backup result. Leave the URL unset or empty to disable pings.

By default, the runtime files are under `/docker/patroni/runtime` and
PgBouncer is published on `127.0.0.1:26432`. Keep the PostgreSQL and etcd data
directories on fast local storage.

## Mã hoá repo pgBackRest

pgBackRest can encrypt the repository with `aes-256-cbc`. Hosts that do not set
`patroni_pgbackrest_repo_cipher_pass` (or set it empty) keep the unencrypted
config unchanged. The cipher applies only to a **new** repository, so enable it
together with a new `patroni_pgbackrest_repo_path`.

1. Generate a long random passphrase straight into Ansible Vault, for example
   with `openssl rand -base64 48`, and keep one more copy outside the controller.
   Losing the passphrase means losing every backup in that repository.
2. In the same change, set `patroni_pgbackrest_repo_cipher_pass:
   "{{ vault_patroni_pgbackrest_repo_cipher_pass }}"` and point
   `patroni_pgbackrest_repo_path` at a new path. Set
   `patroni_pgbackrest_repo_cipher_type` only to override `aes-256-cbc`.
3. Render the config:

   ```sh
   ansible-playbook -i inventories/prod install-patroni-pgbackrest.yml -l <host>
   ```

   Do not run this playbook with `--diff`; it would print the passphrase.
4. Immediately on the Docker host, run `stanza-create` and `check` for `coord`,
   `worker1` and `worker2`, then a full backup, as in step 6 of
   [Host mới](#host-mới). WAL archiving fails until `stanza-create` finishes.
5. `apply-archive-config` is not needed: `archive_command` does not change.

To restore from the old unencrypted repository after the switch, override the
repository on the command line:

```sh
pgbackrest --repo1-path=<old path> --repo1-cipher-type=none ...
```

## Multi-host

The [example inventory](../../inventories/example/README.md#multi-host-patroni-example)
shows the final three-host placement: one etcd member and coordinator per
host, with both Citus worker groups and the tunnel connector on `db1`.

- Connect the hosts over WireGuard. Select local services with
  `patroni_etcd_members`, `patroni_nodes` (`name`, `group`, `kind`), and
  `patroni_run_haproxy` / `patroni_run_pgbouncer`. A PgBouncer without local
  HAProxy needs `patroni_pgbouncer_server_host` and `patroni_pgbouncer_server_port`
  pointing to a reachable proxy.
- Use `patroni_publish` to bind each member to an IP on the WireGuard interface.
  Members on the same host that share ports need distinct alias IPs (e.g.
  `coord1` → `10.77.0.31`). Keep an existing node's advertised name and map it
  in `patroni_extra_hosts` on the other hosts. For a new node that advertises
  its WireGuard IP directly, set `patroni_advertise` and include the IP in
  `patroni_ssl_extra_sans`. Restrict etcd (`2379`/`2380`), PostgreSQL (`5432`)
  and Patroni REST (`8008`) to the private network.
- Make etcd client and peer URLs reachable from every host. Set
  `patroni_etcd_advertise_client_urls: true`, `patroni_etcd_advertise` where
  the advertised host differs from the member name, and `patroni_etcd_hosts`
  to the reachable client endpoints. This runs etcd directly (bypassing the
  image entrypoint, which would otherwise advertise the container IP). On an existing cluster, use
  `etcdctl member update` for any changed peer URL. Run `etcdctl member add`
  on the healthy cluster **before** deploying each new member. Use the
  resulting membership string as `patroni_etcd_initial_cluster` and set
  `patroni_etcd_initial_cluster_state: existing`. Wait for the new member
  to be healthy before the next membership change.
- Point `patroni_ssl_ca_host` to the same existing inventory host on all
  members, including that host itself. Deploy or verify the CA host first.
  Its `ca.key` stays there; Ansible sends only the CSR and public extensions
  for signing and returns the signed certificate and `ca.crt`. Set
  `patroni_ssl_force_regenerate` temporarily to reissue a leaf after changing
  its SANs; recreate or reload consumers to pick up the new certificate.
- When using `patroni_create_replica_methods: [pgbackrest, basebackup]`,
  confirm each group's stanza has a usable backup and test a restore on a
  replica first.
- In multi-host layouts `pgbackrest-citus backup` backs up only a local
  primary. If none is found it reports `primary not on this host` and exits
  successfully; `check` and `info` still require a local primary. Run timers
  on every host eligible to lead a group, and monitor backup freshness in the
  shared repository; a successful timer heartbeat alone can mean it skipped
  a group. Use `patroni_pgbackrest_*_containers` only to override candidates
  derived from the host's `patroni_nodes`.

### Migrate a single-host cluster

Use a private inventory and keep the existing scope, data paths, credentials
and backup repository. Verify backups before starting. For a new cluster,
bootstrap the single-host topology on `db1` first; the example's join
settings are for an existing cluster.

1. Run `install-wireguard.yml` for all three cluster hosts in one play. On
   `db1`, also assign temporary WireGuard aliases for the members that will
   be retired (e.g. `10.77.0.12`/`.13` for `etcd2`/`etcd3` and `10.77.0.32`/`.33`
   for `coord2`/`coord3`). Verify peer reachability before publishing ports.
2. On `db1`, apply the multi-host settings, including the shared CA and
   alias publishes, but keep **all existing members** in the topology,
   including the temporary aliases in `patroni_publish`. Keep the current
   etcd membership and client endpoints until the new members are online.
   If any existing etcd peer URL changes, use `etcdctl member update`.
   Run `install-patroni.yml` for `db1` to render with the default
   `--no-recreate`. From the deployment directory, use
   `docker compose up -d --no-deps --force-recreate <service>` for each etcd
   member in turn; check endpoint health after each. Then roll each Citus
   group: recreate the standbys, wait for streaming and zero lag, switch
   over, and recreate the former primary. If switchover returns HTTP 503
   just after a recreate, wait about 15 seconds, recheck `patronictl list`,
   and retry. Recreate HAProxy and PgBouncer after the nodes.
3. For each new host in turn, run `etcdctl member add <name> --peer-urls=<url>`
   against the healthy cluster (`etcd4` at `http://10.77.0.2:2380`, then
   `etcd5` at `http://10.77.0.3:2380`). The success line says `Member … added`
   (lowercase `added`). Use that invocation's `ETCD_INITIAL_CLUSTER` output,
   not the example's final membership, as `patroni_etcd_initial_cluster`.
   Keep `patroni_etcd_initial_cluster_state: existing` and then run
   `install-patroni.yml` limited to the joining host. Its `patroni_extra_hosts`
   must still include the names of the original members via `db1`'s alias
   map. If the new etcd container crashes after the add and must be retried,
   stop it, remove its ID with `etcdctl member remove`, verify the remaining
   cluster is healthy, then clear **only its data directory**, add it
   again, and recreate it with the new membership. Never delete a member's
   data while it is still in the cluster.
4. Keep `nofailover: true` on each new coordinator until it is streaming
   with zero lag. Remove the tag from `patroni_node_tags`, render again, and
   run `docker restart citus-<name>` for that coordinator. A Patroni reload
   does not see the replacement inode of the single-file config bind mount.
   Recheck streaming and etcd endpoint health before moving to the next host.
5. Once both new members are healthy, remove `etcd2` and `etcd3` by ID with
   `etcdctl member remove`, one at a time. Check `etcdctl endpoint health --cluster`
   after each removal, then stop and remove that member's container. Drop
   those services from the inventory, render with the final membership and
   `patroni_etcd_hosts` on all hosts, and roll PostgreSQL and HAProxy to apply
   the new endpoint list. Keep both old coordinators in the inventory for now.
6. Lower `max_connections` through `patronictl edit-config --group 0`, not
   the bootstrap YAML. Size the limit for all PgBouncer pools and other
   connections combined. For a **decrease**, restart the primary first,
   then the replicas one at a time; verify streaming after each.
7. Retire `coord2` and `coord3` one at a time. Switch over to a retained
   coordinator if the target is primary, then verify the new primary and
   run `docker stop -t 120 citus-<name>` followed by `docker rm citus-<name>`.
   Remove the retired nodes from `patroni_nodes` and remove their temporary
   aliases after finishing the rollout. Patroni retains their replication
   slots for `member_slots_ttl` (30 minutes by default) before dropping them
   automatically.
   Switch back to `coord1` if it is not already primary and you want it to
   lead group 0.

### Small host (8 GB)

For a host with one coordinator, etcd and the proxies, start at
`patroni_pg_shared_buffers: 1536MB`, `patroni_pg_work_mem: 8MB` and
`patroni_pg_max_connections: 150`. Set a coordinator memory limit, e.g.
`patroni_mem_limits: {coord4: {mem_limit: 5g, memswap_limit: 6g}}`, to bound
OOM to that container and leave RAM for etcd and the host. `memswap_limit`
is the combined RAM and swap cap. Set `patroni_host_swap_size: 4G` and
`patroni_host_sysctl: {vm.swappiness: 10, vm.overcommit_memory: 0}` on
dedicated hosts where host-wide tuning is appropriate. The playbook never
resizes an existing `/swapfile`. Optionally set
`patroni_pgbouncer_server_lifetime` and `patroni_pgbouncer_server_idle_timeout`
in seconds to bound the lifetime of pooled server connections.

### Small shared hosts

Set `patroni_oom_score_adj: 0` to remove the stack's OOM preference. The table
is a starting point for a lightly loaded shared host, not a capacity guarantee.
Size for seven PostgreSQL instances plus etcd, proxies, backups, and the other
services on the host. `work_mem` is per query operation; keep enough connections
for Citus workers and PgBouncer server pools.

| Bootstrap variable | Small-host starting point |
| --- | --- |
| `patroni_pg_shared_preload_libraries` | `citus,pg_stat_statements` (default) |
| `patroni_pg_shared_buffers` | `128MB` |
| `patroni_pg_effective_cache_size` | `512MB` |
| `patroni_pg_work_mem` | `4MB` |
| `patroni_pg_maintenance_work_mem` | `64MB` |
| `patroni_pg_max_connections` | `120` |
| `patroni_pg_max_prepared_transactions` | `240` |
| `patroni_pg_max_wal_size` | `1GB` |
| `patroni_pg_min_wal_size` | `256MB` |
| `patroni_pg_max_worker_processes` | `12` |
| `patroni_pg_max_parallel_workers` | `2` |
| `patroni_pg_max_parallel_workers_per_gather` | `1` |
| `patroni_pg_max_parallel_maintenance_workers` | `1` |

These values apply when each group's DCS configuration is first bootstrapped.
Changing `patroni_pg_shared_preload_libraries` does not affect running groups;
use `patronictl edit-config --group <n>` for each group, then perform a
rolling restart.

The image must ship every listed library. Keep `citus` first and list
`pg_search` after it, for example `citus,pg_search,pg_stat_statements` with
`anvu69/patroni-citus:4.1.3-pgbr-pgsearch0.26.6`.

## Production host đang chạy

**Before running either playbook**, match the inventory to the live stack:
keep its data and config mount paths, Compose network, scope/namespace, etcd
token, database, image tags, ports, and credentials. If the PostgreSQL
containers still use the legacy pgBackRest config, set
`patroni_pgbackrest_container_config: /var/log/pgbackrest/conf/pgbackrest.conf`
before deploying. Ansible also renders the config under the existing log mount,
so the current DCS archive command and nightly backup keep using the same path.
Leave `patroni_pgbackrest_timers` unset or `false` to leave existing systemd
units and timers unmanaged.

On the first `install-patroni.yml` run, leave `patroni_compose_recreate`,
`patroni_compose_pull`, `patroni_compose_stop_before_start`, and
`patroni_compose_down_before_start` unset or `false`. The playbook syncs files
and prints the Compose dry-run before `up -d --no-recreate`: running containers
are not restarted or recreated. Compose starts stopped containers and creates
missing ones. Do not run Compose concurrently with the file sync. Afterward,
run manual Compose commands from the deployment directory (default
`/docker/patroni`) as root so Compose can read the managed `.env`. Do not
source it or override its values with exported variables.

Docker log rotation (`patroni_log_max_size`, default `50m`; `patroni_log_max_file`, default `5`) takes effect when each container is recreated.

Apply new image or mount settings only when needed, one service at a time:

```sh
docker compose up -d --no-deps --force-recreate <service>
```

1. Handle one Citus group at a time (`0` coordinator, `1` worker1, `2`
   worker2). Recreate replicas first. After each node, run `patronictl list`
   and wait for the replica to be streaming with zero lag. Run
   `patronictl switchover --group N` from a healthy Patroni node, targeting an
   updated replica. Verify the new primary before recreating the former
   primary, then verify it is streaming with zero lag.
2. Recreate etcd members one at a time. After each, wait for `etcdctl endpoint
   health` to report all three endpoints healthy before moving on.
3. Recreate `haproxy` and `pgbouncer` last. Expect brief client disconnects;
   schedule the change and make sure clients reconnect.

Keep the legacy pgBackRest path through the rollout. **Do not run
`apply-archive-config` until every node in that group mounts the config
directory at `/etc/pgbackrest`.** Once all PostgreSQL nodes have the directory
mount, remove the override and rerun `install-patroni-pgbackrest.yml`. Then
run the commands below on the Docker host. If a group's `archive_mode` was
previously off, run the commands for that group separately: roll-restart it
after applying the archive config and before running `check`.

```sh
for group in coord worker1 worker2; do
  pgbackrest-citus apply-archive-config "$group" || break
  pgbackrest-citus check "$group" || break
done
```

Remove `<log dir>/conf` only after all three checks succeed.

## Hyperdrive qua Workers VPC

1. In Cloudflare, create a remotely managed Cloudflare Tunnel. Store its token
   as `vault_cloudflared_tunnel_token` in the target host's encrypted inventory.
   Allow outbound UDP port 7844 for QUIC. No public hostname or published
   database port is needed.
2. On the target host, set `patroni_pgbouncer_client_tls_sslmode: allow` and run
   `ansible-playbook install-patroni.yml -l <host>` with the deployment inventory.
   Client TLS remains off when the variable is absent or empty. `allow` still
   accepts plaintext from internal clients.
3. From the deployed Patroni Compose directory (default `/docker/patroni`), run
   `docker compose up -d --no-deps pgbouncer`. The playbook uses `--no-recreate`
   by default; this targeted command applies the new mount and network to
   PgBouncer without recreating its dependencies. Expect a brief disconnect.
4. Add `cloudflared-tunnel` to the target host's `vault_services` and run
   `ansible-playbook install-cloudflared-tunnel.yml -l <host>`. If you override
   `patroni_tunnel_network`, set `cloudflared_tunnel_network` to the same name.
   Only PgBouncer and the optional [read PgBouncer](#read-path) join this
   bridge; the connector does not join `citus`.

Upload `ca.crt` from the Patroni SSL directory, not the server certificate or
private key. The server certificate must include `DNS:pgbouncer` so Workers VPC
can verify the hostname. Use the returned CA ID in the VPC service command,
then the returned VPC service ID in the Hyperdrive command:

```sh
npx wrangler cert upload certificate-authority --ca-cert ca.crt --name "$CA_NAME"
npx wrangler vpc service create "$VPC_SERVICE_NAME" --type tcp --tcp-port 5432 \
  --app-protocol postgresql --tunnel-id "$TUNNEL_ID" --hostname pgbouncer \
  --certificate-authority "$CA_ID" --cert-verification-mode verify_full
npx wrangler hyperdrive create "$HYPERDRIVE_NAME" --service-id "$SERVICE_ID" \
  --database "$DB_NAME" --user "$DB_USER" --password "$DB_PASSWORD" --scheme postgresql
```

Add the new Hyperdrive ID to your Worker's Hyperdrive binding. See the
[connector README](../cloudflared-tunnel/README.md) for deployment variables.

### Tunnel replicas on multiple hosts

Workers VPC can resolve `pgbouncer` through one connector and dial the returned
IP through another. Each replica of the same tunnel must therefore reach
PgBouncer at the same bridge IP. Set all three variables to the same values on
the participating hosts, using a subnet that does not overlap any of their
networks:

```yaml
patroni_tunnel_ha_network: patroni_tunnel_ha
patroni_tunnel_ha_subnet: 172.30.90.0/24
patroni_tunnel_ha_pgbouncer_ip: 172.30.90.10
```

This adds a separate bridge and leaves the existing `patroni_tunnel` bridge
in place. After rendering Patroni, run `docker compose up -d --no-deps pgbouncer`
from the Patroni deployment directory on each participating host to attach the
running service; expect a brief disconnect. Before serving traffic across
replicas, attach each connector for that tunnel to the new bridge using its
`network` setting (or `cloudflared_tunnel_network` for the primary connector).

## PgBouncer

To add an application user, create the role on the coordinator, append its
SCRAM verifier entry to the host's `userlist.txt` in place (preserving the inode
of this single-file bind mount), then run `docker exec citus-pgbouncer kill -HUP 1`.
Sending HUP with `docker kill` lets Docker mark the container as manually
stopped, so `unless-stopped` will not start it again after a host reboot.
When `pgbouncer.ini` changes, including via `patroni_pgbouncer_users`, Ansible
replaces the inode of that single-file bind mount, so HUP still sees the old
file. Run `docker restart citus-pgbouncer` to pick up the new file; expect client
connections to drop for a few seconds.

## Read path

```mermaid
flowchart LR
  App -->|5432| P[citus-pgbouncer-ro]
  P -->|5000| H[citus-haproxy-ro]
  H -->|preferred| R[Streaming group 0 replicas]
  H -->|no healthy replica| W[Group 0 primary]
```

Off by default. On a host with a deployed Patroni stack, set
`patroni_run_read_path: true` and `patroni_read_databases: [bidding]` (replace
`bidding` with the databases allowed on the read path). The replica lag limit
is `patroni_read_max_lag` (default `16MB`). The `patroni_read_*` pool variables
in the [example inventory](../../inventories/example/group_vars/all/main.yml)
control pool mode, capacity, lifetime, and idle timeout.

Preview the Compose diff with
`ansible-playbook -i inventories/prod install-patroni-read-path.yml -l <host> --check --diff`,
then run without `--check --diff` to start only the two new services. Connect to
`pgbouncer-ro:5432` on `citus` or `tunnel`; neither proxy publishes host ports.
The reader shares the existing PgBouncer userlist and TLS files; send HUP to
`citus-pgbouncer-ro` after in-place userlist updates. If clients verify the
hostname, include `DNS:pgbouncer-ro` in `patroni_ssl_extra_sans` and ensure the
deployed leaf certificate includes it before rollout.
Use a non-owner role with read-only grants: fallback to the primary does not
enforce read-only SQL. Routing is per server connection, so pooled connections
already on the primary can remain there until they expire.

To drain a replica from reads, set `noloadbalance: true` under that member in
`patroni_node_tags` and reload that Patroni member. HAProxy removes it after the
configured check failures and closes its proxied sessions.

Rollback from the deployment directory:
`docker compose stop haproxy-ro pgbouncer-ro`. Then set
`patroni_run_read_path: false` to omit the services from future renders; the
flag alone does not stop running containers. The write path is unaffected.
To apply later edits to the read-path config files, stop only these two
services before rerunning the targeted playbook so their file bind mounts
pick up the replacements.

## Operational notes

- Set `patroni_coord_shm_size` (default `1g`) or `patroni_worker_shm_size` (default `256m`) to tune PostgreSQL `/dev/shm`; apply changes by recreating one node at a time: replicas first, then switch over and recreate the former primary.
- Mount the entire pgBackRest config directory read-only at `/etc/pgbackrest`,
  not the individual files. Ansible replaces files atomically; a file bind
  mount can stay pinned to the old inode. PostgreSQL runs
  `/etc/pgbackrest/pgbackrest-archive-push.sh %p`. Shared config and log
  mounts use the SELinux `:z` label.
- `edoburu/pgbouncer` needs its host `userlist.txt` readable and writable by
  UID/GID 70. Ansible sets the ownership without overwriting existing entries.
  Keep the plaintext client port off public interfaces; use an SSH tunnel
  for remote administration.
- `io-timeout=300` allows for slow S3 reads. `repo1-bundle=y` reduces
  small-object requests; `repo1-block=y` enables block-level incremental
  backups.
- `patronictl edit-config` needs `--group`: `0` for the coordinator, `1` for
  worker1, and `2` for worker2. Bootstrap YAML does not overwrite an existing
  group's dynamic configuration.