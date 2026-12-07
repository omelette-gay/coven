# Longhorn

Installs [Longhorn](https://longhorn.io/), our default storage class. Called by the bootstrap stack.

The iSCSI packages Longhorn needs on each node are installed by the `omelette.storage` Ansible role. With `backup_bucket`
set, backups go to that GCS bucket, with credentials and a recurring backup job that the platform stack makes, as they
need Vault and Longhorn's CRDs (see [backups and recovery](../../docs/backups-and-recovery.md)). The testlab sets no
bucket, so it only takes local snapshots.

k3s's own local-path storage class is disabled in the Ansible inventory (`disable: [local-storage]`), so Longhorn's is
the only one. This module used to annotate local-path as not the default, but k3s put the annotation back every time it
restarted.
