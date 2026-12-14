//! Combine early lists from separate runs without touching either cache.

use std::collections::HashSet;
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, ensure};
use tempfile::NamedTempFile;

// Match pipeline/library.rs (EARLY_MAX) and pipeline/make.rs (key).
const MAX_KEYS: usize = 8192;
const KEY_LEN: usize = 32;
const MAX_BYTES: usize = MAX_KEYS * (KEY_LEN + 2); // allow CRLF

fn read_list(path: &Path) -> Result<String> {
    let mut list = String::new();
    File::open(path)?
        .take(MAX_BYTES as u64 + 1)
        .read_to_string(&mut list)?;
    ensure!(list.len() <= MAX_BYTES, "early list is too large");
    Ok(list)
}

pub fn run(inputs: &[PathBuf], output: &Path) -> Result<()> {
    gdk_core::ensure_outside_repo(output)?;
    let mut seen = HashSet::new();
    let mut merged = String::new();
    for path in inputs {
        let list = read_list(path).with_context(|| format!("reading {}", path.display()))?;
        for (i, key) in list.lines().enumerate() {
            ensure!(
                key.len() == KEY_LEN && key.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')),
                "{}:{}: expected a lowercase hexadecimal pipeline key",
                path.display(),
                i + 1
            );
            if seen.insert(key.to_owned()) {
                ensure!(
                    seen.len() <= MAX_KEYS,
                    "merged list exceeds {MAX_KEYS} keys"
                );
                if !merged.is_empty() {
                    merged.push('\n');
                }
                merged.push_str(key);
            }
        }
    }
    ensure!(!merged.is_empty(), "no pipeline keys to merge");

    // Publish only the finished list, with no overwrite even for an input alias.
    let parent = output
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    gdk_core::ensure_outside_repo(parent)?;
    let mut file = NamedTempFile::new_in(parent)?;
    file.write_all(merged.as_bytes())?;
    file.persist_noclobber(output)
        .with_context(|| format!("creating {}", output.display()))?;
    println!("Wrote {} distinct pipeline keys", seen.len());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn keeps_first_occurrence_across_snapshots() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let base = dir.path().join("base");
        let later = dir.path().join("later");
        let out = dir.path().join("merged");
        let key = |n: u32| format!("{n:032x}");
        let first = format!("{}\n{}", key(7), key(1));
        let next = format!("{}\r\n{}\r\n", key(1), key(12));
        fs::write(&base, &first)?;
        fs::write(&later, &next)?;
        let inputs = [base.clone(), later.clone(), base.clone()];
        run(&inputs, &out)?;
        let expected = format!("{first}\n{}", key(12));
        assert_eq!(fs::read_to_string(&out)?, expected);
        assert!(run(&inputs, &base).is_err());
        assert_eq!(fs::read_to_string(base)?, first);
        assert_eq!(fs::read_to_string(later)?, next);
        Ok(())
    }

    #[test]
    fn rejects_bad_input_before_creating_output() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let input = dir.path().join("list");
        let out = dir.path().join("merged");
        let inputs = std::slice::from_ref(&input);
        for bad in [
            "0".repeat(31),
            "0".repeat(33),
            "g".repeat(32),
            String::new(),
        ] {
            fs::write(&input, bad)?;
            assert!(run(inputs, &out).is_err());
            assert!(!out.exists());
        }
        Ok(())
    }

    #[test]
    fn refuses_output_under_a_repository_marker() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let input = dir.path().join("input");
        let out = dir.path().join("merged");
        fs::write(dir.path().join(".macbox-root"), "")?;
        fs::write(&input, format!("{:032x}", 1))?;
        assert!(run(&[input], &out).is_err());
        assert!(!out.exists());
        Ok(())
    }

    #[test]
    fn refuses_to_evict_keys_at_the_limit() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let base = dir.path().join("full");
        let later = dir.path().join("later");
        let out = dir.path().join("merged");
        let full = (0..MAX_KEYS)
            .map(|n| format!("{n:032x}"))
            .collect::<Vec<_>>()
            .join("\n");
        fs::write(&base, &full)?;
        fs::write(&later, format!("{MAX_KEYS:032x}"))?;
        let inputs = [base, later.clone()];
        assert!(run(&inputs, &out).is_err());
        assert!(!out.exists());
        fs::write(later, format!("{:032x}", 0))?;
        run(&inputs, &out)?;
        assert_eq!(fs::read_to_string(out)?, full);
        Ok(())
    }
}
