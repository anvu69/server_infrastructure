# Cloudflare Workers VPC tunnel

This connector runs a remotely managed Cloudflare Tunnel for Hyperdrive to
reach the Patroni stack's PgBouncer. The `cloudflared-vpc` Compose project and
container are separate from any existing `cloudflared` deployment.

| Ansible variable | Value |
| --- | --- |
| `cloudflared_tunnel_token` | Required; reference `vault_cloudflared_tunnel_token` from the encrypted inventory. |
| `cloudflared_tunnel_image` | Defaults to `cloudflare/cloudflared:2026.11.2`; overrides must be at least `2025.7.0`. |
| `cloudflared_tunnel_network` | Defaults to `patroni_tunnel`; must match `patroni_tunnel_network`. |
| `cloudflared_tunnel_extra` | Optional per-host list of `{name, token}` entries; defaults to `[]`. |

Follow [Hyperdrive qua Workers VPC](../patroni/README.md#hyperdrive-qua-workers-vpc)
to configure TLS and attach PgBouncer to the dedicated bridge first. Add
`cloudflared-tunnel` to the host's `vault_services`, then run
`ansible-playbook install-cloudflared-tunnel.yml -l <host>` with your inventory.
The playbook runs Compose from `~/docker/cloudflared-tunnel` for the deployment
user and stores the token in its `0600` `.env`, not on the command line.

For additional tunnels, for example from another Cloudflare account, set
`cloudflared_tunnel_extra` in the target host's inventory and reference a
separate Vault token for each entry:

```yaml
cloudflared_tunnel_extra:
  - name: cloudflared-lasotuvi
    token: "{{ vault_cloudflared_tunnel_lasotuvi_token }}"
```

Each name must match `^[a-z0-9][a-z0-9-]+$` and be unique on the host.
`cloudflared-vpc`, `cloudflared`, and `cloudflared-tunnel` are reserved.
Each token must be nonempty. Every extra connector uses its name as both the
Compose project and container name, runs from `~/docker/<name>`, and stores
its own token in a `0600` `.env`. The image and bridge are shared with the
primary connector, whose project, files, and directory stay unchanged.
Removing an entry does not stop an already deployed connector.

The bridge must already exist. Keep other workloads off it and do not join the
Patroni application bridge. The connector needs outbound UDP port 7844 for
QUIC; it publishes no ports and checks readiness over container loopback.
