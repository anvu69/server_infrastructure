# Manticore Search

Manticore Search is a candidate replacement for Meilisearch for full-text search
over an index built from Postgres. Postgres is the source of truth: rebuild the
index from Postgres after data loss. If the Manticore data directory is lost,
redeploy to bootstrap the admin, then recreate any app users and tokens.

1. Add `manticore` to the host's `vault_services`. Reference the encrypted
   `vault_manticore_admin_password` from `manticore_admin_password` and set a
   pinned `manticore_tag`.
2. Ensure the external Docker network already exists on the host and the
   [cloudflared tunnel connector](../cloudflared-tunnel/README.md) is attached
   to it.
3. Run `ansible-playbook -i <inventory> install-manticore.yml -l <host>`.
   The playbook uses Docker Compose v2 and writes a `0600` `.env` file with
   no credentials. Authentication is enabled and the playbook bootstraps
   the admin only if no users exist; redeploying does not rotate its password.
4. Configure a Cloudflare Workers VPC service on that tunnel with origin
   `http://manticore:9308`, then bind it to the Worker. No host port is
   published; Workers reach Manticore through that VPC service.
5. Connect as the admin to create a separate app user with `CREATE USER` and
   grant only the needed table permissions with `GRANT`. `CREATE USER` returns
   a bearer token for HTTP; use `TOKEN` to rotate it. Store the token securely
   and see the [upstream authentication manual](https://manual.manticoresearch.com/Security/Authentication_and_authorization)
   for SQL and HTTP examples.

Docker marks the container healthy when `127.0.0.1:9308` accepts a TCP connection.
The probe sends no HTTP request, so it does not check HTTP responses or
authentication.

| Ansible variable | Value |
| --- | --- |
| `manticore_admin_password` | Required; reference `vault_manticore_admin_password`. Single line, at least 24 characters, and not a placeholder. |
| `manticore_admin_user` | Defaults to `admin`. |
| `manticore_tag` | Required; pinned image tag, e.g. `32.1.3`. |
| `manticore_data_dir` | Defaults to `/data/manticore`; created with mode `0750`. |
| `manticore_uid`, `manticore_gid` | Data directory owner and group; both default to `999`, matching the image's `manticore` user. |
| `manticore_compose_dir` | Defaults to `/docker/manticore`. |
| `manticore_network` | Defaults to `cloudflared_tunnel_network`, or `patroni_tunnel` if unset. |
| `manticore_mem_limit` | Defaults to `4g` for the container. |
