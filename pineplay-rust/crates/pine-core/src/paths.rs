use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PineRuntimePaths {
    pub root: PathBuf,
    pub bin_dir: PathBuf,
    pub runtime_dir: PathBuf,
    pub outputs_dir: PathBuf,
    pub webview_profiles_dir: PathBuf,
    pub db_path: PathBuf,
}

impl Default for PineRuntimePaths {
    fn default() -> Self {
        Self::from_env()
    }
}

impl PineRuntimePaths {
    pub fn from_env() -> Self {
        let base = if let Ok(custom) = std::env::var("PINEPLAY_RUNTIME_ROOT") {
            let trimmed = custom.trim();
            if !trimmed.is_empty() {
                PathBuf::from(trimmed)
            } else {
                default_os_root()
            }
        } else {
            default_os_root()
        };
        Self::with_root(base)
    }

    pub fn with_root(root: impl Into<PathBuf>) -> Self {
        let root = root.into();
        let bin_dir = root.join("bin");
        let runtime_dir = root.join("runtime");
        let outputs_dir = root.join("outputs");
        let webview_profiles_dir = root.join("webview-profiles");
        let db_path = root.join("pineplay.db");
        Self {
            root,
            bin_dir,
            runtime_dir,
            outputs_dir,
            webview_profiles_dir,
            db_path,
        }
    }

    pub fn ensure_dirs(&self) -> std::io::Result<()> {
        std::fs::create_dir_all(&self.root)?;
        std::fs::create_dir_all(&self.bin_dir)?;
        std::fs::create_dir_all(&self.runtime_dir)?;
        std::fs::create_dir_all(&self.outputs_dir)?;
        std::fs::create_dir_all(&self.webview_profiles_dir)?;
        Ok(())
    }

    pub fn webview_profile_dir(&self, app_id: &str) -> PathBuf {
        self.webview_profiles_dir.join(app_id)
    }

    pub fn shared_webview_profile_dir(&self) -> PathBuf {
        self.webview_profiles_dir.join("shared")
    }

    pub fn resource_status_path(&self) -> PathBuf {
        self.runtime_dir.join("resource_status.json")
    }

    pub fn settings_path(&self) -> PathBuf {
        self.runtime_dir.join("settings.json")
    }

    pub fn venv_dir(&self) -> PathBuf {
        self.runtime_dir.join(".venv")
    }

    pub fn browser_venv_dir(&self) -> PathBuf {
        self.runtime_dir.join(".venv-browser")
    }

    pub fn resolve_python_bin(&self) -> Option<PathBuf> {
        let candidates = if cfg!(windows) {
            vec![
                self.venv_dir().join("Scripts").join("python.exe"),
                PathBuf::from("pineplay-rust/python-worker/.venv/Scripts/python.exe"),
                PathBuf::from("python-worker/.venv/Scripts/python.exe"),
            ]
        } else {
            vec![
                self.venv_dir().join("bin").join("python"),
                PathBuf::from("pineplay-rust/python-worker/.venv/bin/python"),
            ]
        };
        candidates.into_iter().find(|p| p.exists())
    }

    pub fn resolve_venv_tool(&self, name: &str) -> Option<PathBuf> {
        let scripts = if cfg!(windows) { "Scripts" } else { "bin" };
        let candidates = [
            self.venv_dir().join(scripts).join(name),
            self.browser_venv_dir().join(scripts).join(name),
            self.bin_dir.join(name),
        ];
        for c in candidates {
            if c.exists() {
                return Some(c);
            }
        }
        find_in_path(name)
    }

    /// Priority order:
    /// 1. %LOCALAPPDATA%\PinePlay\bin\<name>
    /// 2. <exe_dir>\<name>
    /// 3. <exe_dir>\bin\<name>
    /// 4. dev workspace pineplay-rust/bin/<name>
    /// 5. PATH
    pub fn resolve_sidecar(&self, name: &str) -> Option<PathBuf> {
        let runtime_candidate = self.bin_dir.join(name);
        if runtime_candidate.exists() {
            return Some(runtime_candidate);
        }

        if let Ok(exe_path) = std::env::current_exe() {
            if let Some(exe_dir) = exe_path.parent() {
                let adj = exe_dir.join(name);
                if adj.exists() {
                    return Some(adj);
                }
                let sub = exe_dir.join("bin").join(name);
                if sub.exists() {
                    return Some(sub);
                }
            }
        }

        let dev_candidates = [
            PathBuf::from("pineplay-rust/bin").join(name),
            PathBuf::from("bin").join(name),
            PathBuf::from("../../bin").join(name),
            PathBuf::from("../../../bin").join(name),
        ];
        for c in dev_candidates {
            if c.exists() {
                return Some(c);
            }
        }

        find_in_path(name)
    }

    pub fn resolve_python_worker_dir(&self) -> Option<PathBuf> {
        let mut candidates = Vec::new();
        if let Ok(exe_path) = std::env::current_exe() {
            if let Some(dir) = exe_path.parent() {
                candidates.push(dir.join("python-worker"));
                candidates.push(dir.join("resources").join("python-worker"));
                candidates.push(dir.to_path_buf());
            }
        }
        candidates.push(PathBuf::from("pineplay-rust/python-worker"));
        candidates.push(PathBuf::from("python-worker"));
        candidates.push(PathBuf::from("../../python-worker"));
        candidates.push(PathBuf::from("../../../python-worker"));

        candidates
            .into_iter()
            .find(|dir| dir.join("pine_media_worker").join("__main__.py").exists())
    }

    pub fn resolve_setup_script(&self) -> Option<PathBuf> {
        let mut candidates = Vec::new();
        if let Ok(exe_path) = std::env::current_exe() {
            if let Some(dir) = exe_path.parent() {
                candidates.push(dir.join("scripts").join("setup-v1-all.ps1"));
                candidates.push(dir.join("resources").join("scripts").join("setup-v1-all.ps1"));
            }
        }
        candidates.push(PathBuf::from("pineplay-rust/scripts/setup-v1-all.ps1"));
        candidates.push(PathBuf::from("scripts/setup-v1-all.ps1"));
        candidates.push(PathBuf::from("../../scripts/setup-v1-all.ps1"));
        candidates.push(PathBuf::from("../../../scripts/setup-v1-all.ps1"));
        candidates.into_iter().find(|p| p.exists())
    }
}

fn default_os_root() -> PathBuf {
    #[cfg(windows)]
    {
        if let Ok(local) = std::env::var("LOCALAPPDATA") {
            if !local.trim().is_empty() {
                return PathBuf::from(local).join("PinePlay");
            }
        }
    }
    if let Ok(home) = std::env::var("HOME") {
        if !home.trim().is_empty() {
            return PathBuf::from(home).join(".pineplay");
        }
    }
    std::env::temp_dir().join("PinePlay")
}

pub fn find_in_path(name: &str) -> Option<PathBuf> {
    let path_var = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path_var) {
        let full = dir.join(name);
        if full.is_file() {
            return Some(full);
        }
        #[cfg(windows)]
        if !name.to_ascii_lowercase().ends_with(".exe") {
            let exe = dir.join(format!("{name}.exe"));
            if exe.is_file() {
                return Some(exe);
            }
        }
    }
    None
}

pub fn is_existing_file(path: &Path) -> bool {
    path.is_file()
}
