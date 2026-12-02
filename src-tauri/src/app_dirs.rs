//! Where the application keeps its own files on each system.
//!
//! Windows (and any other system except macOS) keeps exactly the locations of
//! earlier versions: `%LOCALAPPDATA%\WVU Bioinstrumentation Studio`, read
//! from the environment so the development sandbox can redirect it.
//!
//! macOS uses the standard per-user folders:
//! `~/Library/Application Support/WVU Bioinstrumentation Studio` for data,
//! `~/Library/Logs/WVU Bioinstrumentation Studio` for the application log
//! (where Console finds it), and `~/Documents` for the default Project folder.
//!
//! The stores are created before Tauri starts, so this cannot use Tauri's
//! path API.
use std::path::PathBuf;
#[cfg(any(target_os = "macos", test))]
use std::path::Path;

/// The application's folder name inside the per-user data and log folders.
pub const APP_DATA_FOLDER: &str = "WVU Bioinstrumentation Studio";

/// The per-user folder that holds `APP_DATA_FOLDER`, or `None` when the
/// system does not name one. Callers keep their own fallback.
pub fn local_data_base() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        home_dir().map(|home| macos_local_data_base(&home))
    }
    #[cfg(not(target_os = "macos"))]
    {
        std::env::var_os("LOCALAPPDATA").map(PathBuf::from)
    }
}

/// The folder that holds `application.log` and its rotated copies.
pub fn log_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        home_dir().map(|home| macos_log_dir(&home))
    }
    #[cfg(not(target_os = "macos"))]
    {
        local_data_base().map(|base| base.join(APP_DATA_FOLDER).join("logs"))
    }
}

/// The user's Documents folder on macOS.
#[cfg(target_os = "macos")]
pub fn documents_dir() -> Option<PathBuf> {
    home_dir().map(|home| home.join("Documents"))
}

/// The home folder from `HOME`, which macOS always sets for a user's
/// processes. A relative value is not trusted.
#[cfg(target_os = "macos")]
pub fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|home| home.is_absolute())
}

#[cfg(any(target_os = "macos", test))]
fn macos_local_data_base(home: &Path) -> PathBuf {
    home.join("Library").join("Application Support")
}

#[cfg(any(target_os = "macos", test))]
fn macos_log_dir(home: &Path) -> PathBuf {
    home.join("Library").join("Logs").join(APP_DATA_FOLDER)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn macos_folders_are_the_standard_per_user_folders() {
        let home = Path::new("/Users/student");
        assert_eq!(
            macos_local_data_base(home).join(APP_DATA_FOLDER),
            Path::new("/Users/student/Library/Application Support/WVU Bioinstrumentation Studio")
        );
        assert_eq!(
            macos_log_dir(home),
            Path::new("/Users/student/Library/Logs/WVU Bioinstrumentation Studio")
        );
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn other_systems_keep_the_local_app_data_folders_of_earlier_versions() {
        let base = std::env::var_os("LOCALAPPDATA").map(PathBuf::from);
        assert_eq!(local_data_base(), base);
        assert_eq!(
            log_dir(),
            base.map(|base| base.join("WVU Bioinstrumentation Studio").join("logs"))
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_folders_follow_the_home_folder() {
        let home = home_dir().expect("HOME is set for tests on macOS");
        assert_eq!(local_data_base(), Some(macos_local_data_base(&home)));
        assert_eq!(log_dir(), Some(macos_log_dir(&home)));
        assert_eq!(documents_dir(), Some(home.join("Documents")));
    }
}
