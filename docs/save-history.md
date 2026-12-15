# Offline save history on macOS

This optional helper watches a single title directory and archives committed XGameSave
containers plus files under `storage`. It never injects input or forces a checkpoint.
Only progress the title writes to disk can be backed up. The title must support saves.

Use a separate, private history directory for each title and user profile, outside
the checkout and data directory. Both paths below are placeholders. The tool uses
the system Python 3 (3.9 or later), local storage and macOS process notifications.

```sh
title="$HOME/my-data/my-title-id"
history_dir="$HOME/Library/Application Support/My Saves/my-title-id"
snapshot() {
    sh tools/macos/save-history.sh --title "$title" --history "$history_dir" "$@"
}
snapshot backup
snapshot status
snapshot list
```

For automatic backups add the following immediately before the final `exec` of
a shell launcher that stays alive until the game exits. Use the same data parent
as the actual launcher. The first call watches the launcher's PID across exec.

```sh
snapshot follow "$$" || exit 1
exec ./macbox.sh run --data-dir "$HOME/my-data" "/path/to/app.exe"
```

The status command shows a timestamp for each committed container. These times
come from the original manifests. The snapshot ID records when the copy was made.
A profile or settings write alone need not mean that story progress was saved.
Status returns a nonzero exit code when live files differ from the snapshot.

The watcher checks for changes every two seconds and again at process exit.
It validates names and lengths in the manifest, verifies listed files, compares
SHA-256 hashes, and publishes a complete directory by rename. It ignores staging
versions. Unchanged payloads do not get a second copy. Failed copies are retried
during play. Check `watch.log` in the history directory for errors. This is a
best-effort local history. A crash before a commit, two updates within the polling
interval, disk failure or a full volume can still cause loss. No automatic cleanup
is performed. Periodically copy verified snapshots to a separate device.

After closing the title, use `snapshot verify ID` with an exact ID from
`snapshot list`. To explicitly switch to that save set run `snapshot restore ID`.
The helper checks for an active session and the runner process, verifies a staged
copy and atomically exchanges the saves directory on macOS. It prints the location
of the previous tree and leaves current settings and caches alone.
