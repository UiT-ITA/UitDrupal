# Data Recovery

## Background

### Database

#### The Write Ahead Log

As part of its ACID (Atomicity, Consistency, Isolation, Durability) promise the database
writes each transaction to a log file, the Write Ahead Log (WAL) before applying it to
the actual data.

This makes it possible for the database to always recover in a consistant state (without
any partially applied transactions) even after a hard crash (e.g. pulling the plug on the
server).

Consistent recovery is possible because at the time of the crash each transaction will either
have been

1. applied completely and written to both the log file and data files, or
2. just have been written to the log file, but not to data, or
3. not even have been written to the log file (completely)

For the first case, everything is fine already. For the second case, where the transaction
has been written to the log only, the transaction can be applied to the data from the information
in the log (rolled forward).

Only in the third case the transaction will be lost.

By only reporting a successful commit after having completely written the transaction to the
WAL, the database ensures that all acknowledged transactions survive even a hard crash.

Non-acknowledged transactions need to be verified / re-tried by the application.

#### Base backup and WAL streaming

The above makes it possible to implement a backup system that makes it possible to restore
the database to any arbitrary point in time (PiT recovery):

By periodically copying the database to a safe location (Base Backup) we already make it
possible to restore to any point in time where a base backup was taken.

In addition, by constantly streaming anything written to the WAL to a safe location we make
it possible to:

- first we restore the latest base backup taken BEFORE the PiT
- then we apply all changes in the WAL up to the desired PiT

This is exactly the path taken by CloudNativePG and offered by RAIL
for their recovery solution.

### Filesystem

Unfortunately for the filesystem a WAL feasible for streaming does not exist (yet).

PiT recovery is thus not possible for the filesystem and we must revert to
periodic backups in case of files.

Usually filesystem changes are much less frequent than database changes, though.
So in practice restoring to the latest snapshot is sufficient.
