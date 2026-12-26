# Tailscale DERP relay

A private DERP relay (`derper`) so tailnet devices that cannot connect
directly, such as a phone on mobile data, relay through a nearby server
instead of Tailscale's shared relays. The image is built on the host from
Tailscale's own source (`go install tailscale.com/cmd/derper@v<version>`);
no third-party image is used.

- HTTPS on `8443/tcp` (ports 80 and 443 are left to the existing proxy),
  STUN on `3478/udp`, host networking so firewalld rules apply and STUN
  sees real client addresses.
- The hostname is the server's public IPv4 address. derper then creates a
  self-signed certificate on first start, and clients pin it through
  `CertName: "sha256-raw:<fingerprint>"` in the derpMap.
- `-verify-clients` is always on: only nodes of the tailnet that the
  host's own `tailscaled` belongs to may use the relay. The host socket
  directory `/var/run/tailscale` is mounted read-only into the container.
- Runs as uid `10001`, read-only root filesystem, no capabilities,
  `restart: unless-stopped`, capped at 1 CPU and 256 MB RAM without swap.
- The certificate, its key and the DERP node key live only in
  `/data/derper` on the host (mode `0700`), never in Git.

## Deploy

1. On the host, log `tailscaled` in to the tailnet (`tailscale up`) and, in
   the Tailscale admin console, disable key expiry for that node. If the
   node key expires, `-verify-clients` rejects every client. The playbook
   stops before changing anything unless `tailscale status` reports
   `BackendState` `Running`.
2. Add `derper` to the host's `vault_services`. All settings have defaults;
   see the commented `derper_*` block in the
   [example inventory](../../inventories/example/group_vars/all/main.yml).
   `derper_hostname` defaults to `ansible_host`, so no address is written
   to a public file.
3. Run `ansible-playbook -i <inventory> install-derper.yml -l <host>`.
   The playbook opens `8443/tcp` and `3478/udp` in the default firewalld
   zone (runtime and permanent, no reload), builds the image, starts the
   container, waits for it to be healthy, then writes the final derpMap
   with the certificate fingerprint to `/docker/derper/derpmap.json` and
   prints it.
4. Paste the printed `derpMap` into the tailnet policy file in the Tailscale
   admin console. [derpmap.example.json](derpmap.example.json) shows the
   shape. Tailscale's own regions stay available as a fallback because
   `OmitDefaultRegions` is not set.

## Check

On the host:

```shell
ss -ulnp | grep ':3478'
curl --insecure https://<host-ip>:8443/derp/probe   # HTTP 200, empty body
docker inspect -f '{{.State.Health.Status}}' derper
```

From a tailnet client after the derpMap is saved, `tailscale netcheck`
lists the `vps` region with its latency, and `tailscale ping <peer>`
shows `via DERP(vps)` while no direct path exists.

## Certificate renewal

The self-signed certificate is valid for one year. To renew it, delete
`/data/derper/certs/<host-ip>.crt` and `.key`, rerun the playbook and paste
the new derpMap, because the fingerprint changes.

## Roll back

1. Remove the `vps` region (`derpMap`) from the tailnet policy file first,
   so clients stop selecting the relay.
2. On the host:

   ```shell
   cd /docker/derper && docker compose -p derper down --rmi local
   firewall-cmd --zone=public --remove-port=8443/tcp --remove-port=3478/udp
   firewall-cmd --permanent --zone=public --remove-port=8443/tcp --remove-port=3478/udp
   ```

3. Remove `derper` from the host's `vault_services`. Delete `/data/derper`
   and `/docker/derper` only if the certificate is no longer wanted.

| Ansible variable | Value |
| --- | --- |
| `derper_version` | Tailscale release to build, default `1.96.2`. Keep close to the host's `tailscaled`. |
| `derper_go_version` | `golang:<version>-alpine` builder tag, default `1.26.1` (the Go version that release requires). |
| `derper_hostname` | Public IPv4 address, defaults to `ansible_host`. Must be an IP for the self-signed certificate. |
| `derper_port`, `derper_stun_port` | Default `8443` and `3478`. |
| `derper_data_dir` | Default `/data/derper`, owned by `derper_uid`, mode `0700`. |
| `derper_compose_dir` | Default `/docker/derper`. |
| `derper_uid` | Container user and data owner, default `10001`. |
| `derper_cpus`, `derper_mem_limit` | Default `1.0` and `256m`; swap is included in the memory cap. |
| `derper_region_id`, `derper_region_code`, `derper_region_name` | derpMap region, default `900`, `vps`, `Self-hosted VPS`. |
