# Example inventory

`srv1` is the standalone example. The plaintext `vault.example.yml` files
show how to supply shared secrets, connection settings, and each host's
`vault_services` list. Ansible reads the samples as ordinary inventory
variables, so you can inspect the hierarchy with
`ansible-inventory -i inventories/example --list`. If the project
configuration points at vault identities you do not have, select a local
Ansible configuration with no vault identities for this command.

Copy this directory before adding your server details. Follow the public
clone steps in the [project README](../../README.md#public-clones) to fill
in and encrypt the copied inventory. See [Playbook variables](../../docs/variables.md)
for the inputs used by each service.

## Multi-host Patroni example

The three-host example runs etcd and a Citus coordinator on each host over
WireGuard. [`db1`](host_vars/db1/main.yml) also runs both worker groups and
the tunnel connector; [`db2`](host_vars/db2/main.yml) and
[`db3`](host_vars/db3/main.yml) are 8 GB coordinator hosts.

The files show the final placement, not an inventory to bootstrap all at
once. Follow the [Patroni migration runbook](../../docker/patroni/README.md#migrate-a-single-host-cluster)
to get there. Use a copied, private inventory with encrypted Vault files and
limit the WireGuard play to `db1,db2,db3`; `srv1` is a separate example.
