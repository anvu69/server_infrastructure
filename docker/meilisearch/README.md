# Meilisearch

Meilisearch serves full-text search over an index built from Postgres. Postgres
is the source of truth: rebuild the index from Postgres after data loss rather
than backing up Meilisearch separately.

1. Add `meilisearch` to the host's `vault_services`. Reference the encrypted
   `vault_meilisearch_master_key` from `meilisearch_master_key` and set a pinned
   `meilisearch_tag`.
2. Ensure the external Docker network already exists on the host and the
   [cloudflared tunnel connector](../cloudflared-tunnel/README.md) is attached
   to it.
3. Run `ansible-playbook -i <inventory> install-meilisearch.yml -l <host>`.
   The playbook uses Docker Compose v2 and writes a `0600` `.env` file.
4. Configure a Cloudflare Workers VPC service on that tunnel with origin
   `http://meilisearch:7700`, then bind it to the Worker. No host port is
   published; Workers reach Meilisearch through that VPC service.

| Ansible variable | Value |
| --- | --- |
| `meilisearch_master_key` | Required; reference `vault_meilisearch_master_key`. At least 32 characters and not a placeholder. |
| `meilisearch_tag` | Required; pinned image tag, e.g. `v1.56.2`. |
| `meilisearch_data_dir` | Defaults to `/data/meilisearch`; created with mode `0750`. |
| `meilisearch_compose_dir` | Defaults to `/docker/meilisearch`. |
| `meilisearch_network` | Defaults to `cloudflared_tunnel_network`, or `patroni_tunnel` if unset. |
| `meilisearch_mem_limit` | Defaults to `2g` for the container. |
| `meilisearch_max_indexing_memory` | Defaults to `1Gb` for indexing. |
| `meilisearch_max_indexing_threads` | Defaults to `2` indexing threads. |
