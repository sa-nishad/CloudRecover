# Backup freshness and retention (proposal)

**Status: proposed and untested.** CloudRecover recovers the database from a cross-region RDS snapshot. The quality of that recovery depends on how recent the snapshot is and whether a usable one exists. This document proposes checks and a retention policy so that recovery-point freshness is explicit rather than assumed.

## Problem

The recovery workflow can select the latest eligible snapshot when none is specified. Nothing currently verifies that the selected snapshot is recent enough, so a stale snapshot would be restored silently and the data-loss window (RPO) could be far larger than expected.

## Proposed freshness check

The check should run against the snapshot copy in the recovery region (eu-west-2), because the primary region may be unavailable during the outage being recovered from. Before relying on it, confirm which creation time a copied snapshot reports, so that its age is measured from when the data was captured and not from when the copy was made.

Before restoring, the recovery workflow would:

1. Look up the selected snapshot and read its creation time.
2. Compute its age at the time the workflow starts.
3. Compare the age with a configured maximum, for example a workflow input or repository variable named `MAX_SNAPSHOT_AGE_HOURS`.
4. If the snapshot is older than the maximum, log a clear warning and stop by default. Recovery can continue only with an explicit override input (for example `allow_stale=true`), so that restoring stale data is a deliberate decision rather than a silent one.
5. Write the snapshot identifier and age into the workflow summary so every recovery records which recovery point was used.

The maximum age should be derived from the RPO the project is willing to accept, which in turn should come from the measurements described in docs/rto-rpo-measurement.md. The value should be chosen by the project owner; this document does not set one.

## Proposed retention policy

- Keep enough recent automated snapshots in the primary region to cover the chosen freshness window plus a safety margin. RDS automated backups are limited to 35 days of retention and are deleted with the instance.
- Keep cross-region copies in eu-west-2 for the same period, and monitor that each copy completes.
- Keep a small number of older snapshots for a longer period so that a problem discovered late, such as silent data corruption, can still be recovered from. This needs manual snapshots or AWS Backup, because automated backups cannot be kept that long.
- Never delete a snapshot that is currently referenced by an in-progress recovery. One way to enforce this is to tag the snapshot when a recovery starts and have the cleanup job skip tagged snapshots.
- Review snapshot storage cost alongside the cost guidance in the README.

## Monitoring ideas

- A CloudWatch alarm or scheduled check that fires when no new cross-region snapshot copy has appeared within the freshness window.
- A periodic restore test of a recent snapshot into a throwaway instance to confirm that copies are actually restorable.

## Open questions

- Which maximum snapshot age is acceptable for this application?
- Should a stale snapshot block recovery, or recover with a loud warning, given that an outage is already in progress? This proposal suggests blocking by default with an explicit override.
- Whether snapshots are taken by RDS automated backups, a scheduled job, or both, and how the cross-region copy is triggered today.
