# Open DERP relay for other tailnets

A second, separate `derper` that a **different** Tailscale account (another
tailnet) can use as a relay. The [derper](../derper/README.md) instance
keeps `-verify-clients` and only serves the owner's tailnet. This one
cannot verify clients from another tailnet through the host's `tailscaled`,
so it runs **without** `-verify-clients`.

## Risk: this is an open relay

Anyone who learns `IP:8444` can use it, from any tailnet. DERP traffic is
end-to-end encrypted by WireGuard, so the relay cannot read it, but a
stranger can spend the host's bandwidth and CPU. The guards below limit
the damage; they do not prevent use:

| Guard | Default |
| --- | --- |
| CPU | `0.5` of one core (`derper_open_cpus`) |
| RAM | `256m`, no swap (`derper_open_mem_limit`) |
| New connections | firewalld rich rule on `8444/tcp` only: at most 30 new connections per minute in total (`derper_open_new_conn_limit`, firewalld `limit value`). Extra attempts are rejected by the firewall; existing connections are not counted, because firewalld accepts established traffic before zone rules. The limit is global, not per source, and counts every new SYN (retransmits too, no handshake needed). About one spoofed SYN every 2 seconds keeps the quota empty, which blocks **all** new and reconnecting clients for as long as it lasts, very cheaply. Existing connections keep working, derper does not crash, and clients fall back to other DERP regions. If that happens, stop the relay (see [Stop quickly](#stop-quickly)) or raise the limit. derper's own `-accept-connection-limit` is **not** used: in 1.96.2, exceeding it makes derper exit, which an attacker could turn into a crash loop. Only IPv4 is allowed, matching the derpMap. The limit needs a default zone that rejects unmatched traffic; the playbook refuses a zone with target `ACCEPT`. |
| Concurrent connections | about 500 (`nofile` 512 for the container, `derper_open_nofile`) |
| Processes | `pids_limit: 128` |
| Bandwidth | **No limit.** Docker has no network bandwidth cgroup, and shaping with `tc` on the production interface is not worth the risk. The CPU cap does not save you: 0.5 core of Go TLS with AES-NI can still relay a few hundred Mbit/s, enough to fill the uplink and the VPS's monthly traffic quota and slow RustDesk (`hbbr`) and database clients. Check `docker stats derper-open` (NET I/O) and the provider's traffic counter, and stop the relay if usage grows unexpectedly. |
| Isolation | uid `10002` (derper uses `10001`), read-only root filesystem, `cap_drop: ALL`, `no-new-privileges`, own data directory `/data/derper-open` with its own certificate and node key |

Do not publish the IP and port. Give the derpMap only to the other tailnet's
admin. Watch the container in Beszel and stop it if traffic looks wrong
(see [Stop quickly](#stop-quickly)).

A closed alternative is to run a second `tailscaled` on the host that is
logged in to the **other** tailnet, and point this relay at it with
`-verify-clients -socket=<its socket>`. Only that tailnet could use the
relay, but the other account has to authorize that node in its tailnet.

## Deploy

1. Check on the host that the ports are free and that `8444/tcp` is not
   open as a plain port (that would bypass the rate limit; the playbook
   also removes it):

   ```shell
   ss -lntup | grep -E ':(8444|3479)\b'     # prints nothing
   zone=$(firewall-cmd --get-default-zone)
   firewall-cmd --zone="$zone" --query-port=8444/tcp; firewall-cmd --permanent --zone="$zone" --query-port=8444/tcp   # both: no
   ```
2. Add `derper-open` to the host's `vault_services`. All settings have
   defaults; see the commented `derper_open_*` block in the
   [example inventory](../../inventories/example/group_vars/all/main.yml).
3. Run `ansible-playbook -i <inventory> install-derper-open.yml -l <host>`.
   - The playbook rejects a non-public IP and ports that collide with
     derper (`derper_port`, `derper_stun_port`), SSH, HTTP(S), RustDesk or
     WireGuard (`wireguard_port`).
   - It compiles derper once per version, in a container capped at 1 CPU
     and 1 GB RAM.
   - It starts the container and waits until it is healthy. Only then does
     it allow `8444/tcp` through a rate-limited rich rule and opens
     `3479/udp` in the default firewalld zone.
   - It writes the derpMap to `/docker/derper-open/derpmap.json` (mode
     `0600`) and prints it with the certificate expiry date.

   The playbook does not touch the derper instance, its files, its ports
   or `tailscaled`.
4. Send the printed derpMap to the other tailnet's admin, privately. They
   paste it into their tailnet policy file.
   [derpmap.example.json](derpmap.example.json) shows the shape: region
   `901`, code `vps2`, DERP port `8444`, STUN port `3479`, and the
   instance's own `CertName`.

## Check

```shell
ss -ulnp | grep ':3479'
ss -tlnp | grep ':8444'
curl --insecure https://<host-ip>:8444/derp/probe   # HTTP 200
docker inspect -f '{{.State.Health.Status}}' derper-open
docker stats --no-stream derper-open
```

From a device of the other tailnet, after its admin saves the derpMap,
`tailscale netcheck` lists region `vps2`.

## Stop quickly

```shell
cd /docker/derper-open && docker compose -p derper-open stop
```

The container stays stopped across reboots until you run `up -d` again or
rerun the playbook; rerunning the playbook starts it again, so also remove
`derper-open` from the host's `vault_services` to keep it off. To block
the ports as well (runtime only; see Roll back for the permanent rules):

```shell
zone=$(firewall-cmd --get-default-zone)
rule=$(sed -n 1p /docker/derper-open/firewall.state)
firewall-cmd --zone="$zone" --remove-rich-rule="$rule"
firewall-cmd --zone="$zone" --remove-port="$(sed -n 2p /docker/derper-open/firewall.state)"
```

`/docker/derper-open/firewall.state` exists only after a playbook run that
reached the firewall step; without it, nothing was opened.

## Certificate renewal

The self-signed certificate is valid for one year. Every playbook run
prints the expiry date and warns when it is less than 30 days away.

1. Run:

   ```shell
   cd /docker/derper-open && docker compose -p derper-open down
   rm /data/derper-open/certs/<host-ip>.crt /data/derper-open/certs/<host-ip>.key
   ```

2. Rerun the playbook.
3. Send the new derpMap, because the fingerprint changes. The other
   tailnet falls back to Tailscale's relays until its admin saves it.

## Roll back

1. Ask the other tailnet's admin to remove region `901` from their policy
   file.
2. On the host:

   ```shell
   cd /docker/derper-open && docker compose -p derper-open down --rmi all
   zone=$(firewall-cmd --get-default-zone)
   rule=$(sed -n 1p /docker/derper-open/firewall.state)   # the rule the playbook added
   firewall-cmd --zone="$zone" --remove-rich-rule="$rule"
   firewall-cmd --zone="$zone" --remove-port="$(sed -n 2p /docker/derper-open/firewall.state)"
   firewall-cmd --permanent --zone="$zone" --remove-rich-rule="$rule"
   firewall-cmd --permanent --zone="$zone" --remove-port="$(sed -n 2p /docker/derper-open/firewall.state)"
   ```

3. Remove `derper-open` from the host's `vault_services`.
4. Delete `/data/derper-open` and `/docker/derper-open` if they are no
   longer wanted. This does not affect derper, which uses `/data/derper`
   and `/docker/derper`.

| Ansible variable | Value |
| --- | --- |
| `derper_open_version`, `derper_open_go_version` | Tailscale release and Go compiler tag, default `1.96.2` and `1.26.1`. |
| `derper_open_build_cpus`, `derper_open_build_mem_limit` | Compile caps, default `1` and `1g`. |
| `derper_open_hostname` | Public IPv4, defaults to `ansible_host`. |
| `derper_open_port`, `derper_open_stun_port` | Default `8444` and `3479`. |
| `derper_open_data_dir`, `derper_open_compose_dir` | Default `/data/derper-open` and `/docker/derper-open`. |
| `derper_open_uid` | Default `10002`. |
| `derper_open_cpus`, `derper_open_mem_limit` | Default `0.5` and `256m`. |
| `derper_open_new_conn_limit` | firewalld limit for new HTTPS connections, default `30/m`. The playbook records the applied rule and STUN port in `/docker/derper-open/firewall.state`; when the limit or a port changes, it removes the old rule and port before adding the new ones. |
| `derper_open_nofile` | Open file limit, roughly the concurrent connection cap, default `512`. |
| `derper_open_region_id`, `derper_open_region_code`, `derper_open_region_name` | Default `901`, `vps2`, `Shared VPS relay`. |
