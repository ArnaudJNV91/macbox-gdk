# Developing MacBox GDK

## First-Time Setup

```bash
cargo xtask install-hooks
cargo xtask policy
cargo test --workspace
```

The pre-commit hook runs `cargo xtask policy --staged` to check staged files against the asset policy.

## Building & Testing

### Host-native (macOS / Linux / Windows)
```bash
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
cargo xtask policy
```

### Cross-compiling for Wine on macOS (`x86_64-pc-windows-gnullvm`)
```bash
cargo build --release -p gdk-run --target x86_64-pc-windows-gnullvm
sh tools/macos/metal-bridge.sh target/metal tools/macos/gnullvm-cc.sh
tools/macos/test-metal.sh
```

## Runtime Data Placement

Never point caches, captures, or test binaries inside this repository. `gdk_core::ensure_outside_repo` checks for the `.macbox-root` marker file and refuses writes inside any clone. Configure external paths via `macbox.toml` (copied from [macbox.example.toml](macbox.example.toml)) or `MACBOX_*` environment variables.

## Combining early pipeline lists from independent caches

Runs using one cache already remember the pipelines they use. For separate cache
snapshots of the same title, build and settings, combine their early lists into
a new file outside the repository. Stop the runs first and use a fresh output
path in an existing directory.

```sh
cargo xtask merge-early-pipelines --output "$work/early-pipelines.txt" \
    "$base/early-pipelines.txt" "$other/early-pipelines.txt"
```

The first occurrence of each key wins. Put the preferred list first. An invalid
key or more than 8,192 distinct keys aborts the merge. The lists contain no
version information, so check compatibility before selecting inputs. Use the
result as the early list in a separate cache copy and keep the sources private.
This only selects pipelines for an early start when the title creates them.
It does not compile shaders, copy archives or change the runtime's eviction
policy. More early work can increase load time.
