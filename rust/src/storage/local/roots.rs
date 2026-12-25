//! Host OS root/volume discovery and filesystem metadata mapping.

use std::path::PathBuf;
use std::time::UNIX_EPOCH;

use super::paths::fs_path_to_local_virtual;
use crate::models::{infer_file_type, FileEntry, LocalRootEntry};

/// Discovers quick-access local directories and mounted disks/volumes on the host OS.
pub fn list_local_roots() -> Vec<LocalRootEntry> {
    let mut roots = Vec::<LocalRootEntry>::new();
    let mut seen = std::collections::HashSet::<String>::new();

    let mut push = |name: String, path: PathBuf, kind: &str| {
        if !path.exists() {
            return;
        }
        let vpath = fs_path_to_local_virtual(&path);
        if seen.insert(vpath.clone()) {
            roots.push(LocalRootEntry {
                name,
                path: vpath,
                kind: kind.to_string(),
            });
        }
    };

    #[cfg(target_os = "android")]
    {
        let internal = PathBuf::from("/storage/emulated/0");
        if internal.exists() {
            push("Internal Storage".to_string(), internal.clone(), "drive");
            push(
                "Download".to_string(),
                internal.join("Download"),
                "downloads",
            );
            push("DCIM".to_string(), internal.join("DCIM"), "dcim");
            push(
                "Documents".to_string(),
                internal.join("Documents"),
                "documents",
            );
            push("Movies".to_string(), internal.join("Movies"), "folder");
        }
        if let Ok(rd) = std::fs::read_dir("/storage") {
            for entry in rd.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                if name == "emulated" || name == "self" {
                    continue;
                }
                let p = entry.path();
                if p.is_dir() {
                    push(name, p, "volume");
                }
            }
        }
        roots
    }

    #[cfg(windows)]
    {
        if let Ok(profile) = std::env::var("USERPROFILE") {
            let home = PathBuf::from(profile);
            push("Desktop".to_string(), home.join("Desktop"), "desktop");
            push("Downloads".to_string(), home.join("Downloads"), "downloads");
            push("Documents".to_string(), home.join("Documents"), "documents");
            push("Home".to_string(), home, "home");
        }
        for letter in b'A'..=b'Z' {
            let ch = char::from(letter);
            let drive = format!("{ch}:\\");
            let p = PathBuf::from(&drive);
            if p.exists() {
                push(format!("{ch}:"), p, "drive");
            }
        }
        roots
    }

    #[cfg(target_os = "macos")]
    {
        if let Ok(home_str) = std::env::var("HOME") {
            let home = PathBuf::from(home_str);
            push("Home".to_string(), home.clone(), "home");
            push("Desktop".to_string(), home.join("Desktop"), "desktop");
            push("Downloads".to_string(), home.join("Downloads"), "downloads");
            push("Documents".to_string(), home.join("Documents"), "documents");
        }
        push("/".to_string(), PathBuf::from("/"), "root");
        if let Ok(rd) = std::fs::read_dir("/Volumes") {
            for entry in rd.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                let p = entry.path();
                if p.is_dir() {
                    push(name, p, "volume");
                }
            }
        }
        roots
    }

    #[cfg(all(unix, not(target_os = "android"), not(target_os = "macos")))]
    {
        if let Ok(home_str) = std::env::var("HOME") {
            let home = PathBuf::from(&home_str);
            push("Home".to_string(), home.clone(), "home");
            for (label, candidates, kind) in [
                ("Desktop", &["Desktop", "桌面"][..], "desktop"),
                ("Downloads", &["Downloads", "下载"][..], "downloads"),
                ("Documents", &["Documents", "文档"][..], "documents"),
            ] {
                for cand in candidates {
                    let p = home.join(cand);
                    if p.is_dir() {
                        push(label.to_string(), p, kind);
                        break;
                    }
                }
            }
        }
        push("/".to_string(), PathBuf::from("/"), "root");
        let user = std::env::var("USER").unwrap_or_default();
        let mount_bases = [
            if !user.is_empty() {
                Some(PathBuf::from(format!("/media/{user}")))
            } else {
                None
            },
            if !user.is_empty() {
                Some(PathBuf::from(format!("/run/media/{user}")))
            } else {
                None
            },
            Some(PathBuf::from("/mnt")),
        ];
        for base in mount_bases.into_iter().flatten() {
            if let Ok(rd) = std::fs::read_dir(&base) {
                for entry in rd.flatten() {
                    let p = entry.path();
                    if p.is_dir() {
                        let name = entry.file_name().to_string_lossy().to_string();
                        push(name, p, "volume");
                    }
                }
            }
        }
        roots
    }
}

pub(super) fn metadata_to_entry(
    name: String,
    vpath: String,
    meta: &std::fs::Metadata,
) -> FileEntry {
    let is_dir = meta.is_dir();
    let size = if is_dir {
        0
    } else {
        i64::try_from(meta.len()).unwrap_or(i64::MAX)
    };
    let modified_at = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .and_then(|d| i64::try_from(d.as_secs()).ok())
        .unwrap_or(0);
    FileEntry {
        file_type: infer_file_type(&name, is_dir),
        name,
        path: vpath,
        is_dir,
        size,
        modified_at,
        thumb_url: None,
        etag: None,
        sign: None,
    }
}
