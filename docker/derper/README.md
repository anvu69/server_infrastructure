# Tailscale DERP relay

A private DERP relay (`derper`) so tailnet devices that cannot connect
directly, such as a phone on mobile data, relay through a nearby server
instead of Tailscale's shared relays. derper is compiled on the host from
Tailscale's own source (`go install tailscale.com/cmd/derper@v<version>`,
plus the `tailscale` CLI for the healthcheck) in a `golang` container
capped at 1 CPU and 1 GB RAM with a 15-minute timeout, then copied into a
small Alpine runtime image. No third-party derper image is used. A failed
or timed-out compile removes its container and partial binaries.

- HTTPS on `8443/tcp` (ports 80 and 443 are left to the existing proxy),
  STUN on `3478/udp`, host networking so firewalld rules apply and STUN
  sees real client addresses.
- The hostname is the server's public IPv4 address; the playbook rejects
  private, CGNAT/Tailscale (`100.64.0.0/10`), loopback, link-local,
  documentation and multicast addresses. derper then creates a
  self-signed certificate on first start, and clients pin it through
  `CertName: "sha256-raw:<fingerprint>"` in the derpMap.
- `-verify-clients` is always on. derper asks the host's own `tailscaled`
  about every connecting node, so a client is accepted only if that
  `tailscaled` can see it. Being in the same tailnet is not enough: the
  tailnet ACL must let the derper host see every device that should use
  the relay (for example an ACL or grant from the host's tag or user to
  those devices). The host socket directory `/var/run/tailscale` is
  mounted read-only into the container.
- The playbook adds a `tailscaled` drop-in with `RuntimeDirectoryPreserve=yes`
  and reloads systemd without restarting `tailscaled`. Without it systemd
  deletes `/run/tailscale` when `tailscaled` stops, and the container keeps
  the old, empty directory after `tailscaled` comes back.
- The healthcheck requires `tailscale status` to report `BackendState`
  `Running` (it is not when the node is logged out or its key expired) and
  `/debug/check` on loopback to pass, which verifies derper's own node key
  through `tailscaled`. The container turns unhealthy when clients cannot
  be verified, and the deploy fails instead of opening ports.
- `/debug/` (pprof, expvars) answers loopback and Tailscale IPs, by
  derper's design. Every peer that can reach the host over the tailnet can
  read it; it is not reachable from the Internet.
- Runs as uid `10001`, read-only root filesystem, no capabilities,
  `restart: unless-stopped`, capped at 1 CPU and 256 MB RAM without swap.
- The certificate, its key and the DERP node key live only in
  `/data/derper` on the host (mode `0700`), never in Git.

## Before deploying

Run these read-only commands on the host and check the results:

```shell
tailscale version
tailscale status --json --peers=false | grep -E '"BackendState"|"Version"'
systemctl show tailscaled -p RuntimeDirectory -p RuntimeDirectoryPreserve -p DropInPaths
ss -lntup | grep -E ':(8443|3478)\b'
firewall-cmd --get-default-zone; firewall-cmd --get-active-zones
nproc; free -m
getenforce
```

- `BackendState` is `Running`, and the version before the first `-` equals
  `derper_version`. The playbook fails otherwise.
- `ss` prints nothing: no other process uses `8443/tcp` or `3478/udp`.
- The public interface is in the default firewalld zone, because the
  playbook opens the ports there.
- There is about 1 GB of free RAM for the one-off compile.
- `getenforce`: with SELinux `Enforcing`, check that Docker does not run
  with `--selinux-enabled` (`docker info --format '{{.SecurityOptions}}'`
  has no `selinux`). If it does, containers cannot use the tailscaled
  socket mount without relabelling; the deploy then stops at the
  healthcheck before any port is opened.

## Deploy

1. On the host, log `tailscaled` in to the tailnet (`tailscale up`) and, in
   the Tailscale admin console, disable key expiry for that node. If the
   node key expires, `-verify-clients` rejects every client.
2. Check that the tailnet ACL lets the host see every device that should
   use the relay (see above).
3. Add `derper` to the host's `vault_services`. All settings have defaults;
   see the commented `derper_*` block in the
   [example inventory](../../inventories/example/group_vars/all/main.yml).
   `derper_hostname` defaults to `ansible_host`, so no address is written
   to a public file.
4. Run `ansible-playbook -i <inventory> install-derper.yml -l <host>`.
   The playbook checks `tailscaled`, compiles derper once per version,
   builds the runtime image, starts the container and waits until it is
   healthy. Only then does it open `8443/tcp` and `3478/udp` in the default
   firewalld zone (runtime and permanent, no reload). Finally it writes the
   derpMap with the certificate fingerprint to `/docker/derper/derpmap.json`
   (mode `0600`) and prints it with the certificate expiry date. The output
   contains the host's IP, so do not paste it anywhere public.
5. Paste the printed `derpMap` into the tailnet policy file in the Tailscale
   admin console. [derpmap.example.json](derpmap.example.json) shows the
   shape. Tailscale's own regions stay available as a fallback because
   `OmitDefaultRegions` is not set.

## Check

On the host:

```shell
ss -ulnp | grep ':3478'
curl --insecure https://<host-ip>:8443/derp/probe   # HTTP 200, empty body
docker inspect -f '{{.State.Health.Status}}' derper   # healthy
```

From a tailnet client after the derpMap is saved, `tailscale netcheck`
lists the `vps` region with its latency, and `tailscale ping <peer>`
shows `via DERP(vps)` while no direct path exists. A node outside the
tailnet must be rejected.

## Monitoring

`restart: unless-stopped` does not act on health, and STUN keeps
answering while the container is unhealthy, so clients can still pick the
`vps` region and then be refused. Alert on the `derper` container's
health in the monitoring the host already reports to (Beszel agent or
Better Stack collector), or check it by hand:

```shell
docker inspect -f '{{.State.Health.Status}}' derper
docker inspect -f '{{json .State.Health.Log}}' derper   # last probe output
```

If it is unhealthy, log the host's `tailscaled` back in, or remove the
`derpMap` from the tailnet policy file until it is fixed.

## Certificate renewal

The self-signed certificate is valid for one year, and clients reject it
once it expires. Every playbook run prints the expiry date and warns when
it is less than 30 days away. derper only creates a certificate at start,
so remove the container before deleting the files:

```shell
cd /docker/derper && docker compose -p derper down
rm /data/derper/certs/<host-ip>.crt /data/derper/certs/<host-ip>.key
```

Then rerun the playbook and paste the new derpMap, because the fingerprint
changes. The relay is unavailable from `down` until the new derpMap is
saved; Tailscale's own relays carry traffic meanwhile.

## Upgrade

Upgrade `tailscaled` on the host first, then set `derper_version` to the
same release and rerun the playbook. It compiles the new version into
`/docker/derper/build/<version>/` and recreates the container.

## Roll back

1. Remove the `vps` region (`derpMap`) from the tailnet policy file first,
   so clients stop selecting the relay.
2. On the host:

   ```shell
   cd /docker/derper && docker compose -p derper down --rmi all
   docker image rm golang:<go-version>-alpine   # compile image, if unused elsewhere
   zone=$(firewall-cmd --get-default-zone)
   firewall-cmd --zone="$zone" --remove-port=8443/tcp --remove-port=3478/udp
   firewall-cmd --permanent --zone="$zone" --remove-port=8443/tcp --remove-port=3478/udp
   rm /etc/systemd/system/tailscaled.service.d/10-derper-preserve-runtime.conf
   systemctl daemon-reload
   ```

3. Remove `derper` from the host's `vault_services`. Delete `/data/derper`
   and `/docker/derper` only if the certificate is no longer wanted;
   `/docker/derper/build/` holds one compiled binary set per version.

| Ansible variable | Value |
| --- | --- |
| `derper_version` | Tailscale release to build, default `1.96.2`. Must equal the host's `tailscaled` release. |
| `derper_go_version` | `golang:<version>-alpine` compiler tag, default `1.26.1` (the Go version that release requires). |
| `derper_build_cpus`, `derper_build_mem_limit` | Compile container caps, default `1` and `1g` (swap included). The compile has a 15-minute timeout. |
| `derper_hostname` | Public IPv4 address, defaults to `ansible_host`. Must be an IP for the self-signed certificate. |
| `derper_port`, `derper_stun_port` | Default `8443` and `3478`. |
| `derper_data_dir` | Default `/data/derper`, owned by `derper_uid`, mode `0700`. |
| `derper_compose_dir` | Default `/docker/derper`. |
| `derper_uid` | Container user and data owner, default `10001`. |
| `derper_cpus`, `derper_mem_limit` | Runtime caps, default `1.0` and `256m`; swap is included in the memory cap. |
| `derper_region_id`, `derper_region_code`, `derper_region_name` | derpMap region, default `900`, `vps`, `Self-hosted VPS`. |
