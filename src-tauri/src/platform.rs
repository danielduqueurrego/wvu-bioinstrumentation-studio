//! Operating-system differences shared by several parts of the application:
//! where it keeps its own data, the user's home and Documents folders, the
//! serial-port list, and whether the bundled Intel tools can run.
//!
//! Every Windows branch keeps the behavior of the Windows-only releases
//! (1.0 and 1.1): the same environment variables and the same folders, so
//! existing catalogs, calibrations, logs and settings are found where they are.

use std::path::{Path, PathBuf};

/// The operating system's name in user-facing texts.
pub const OS_NAME: &str = if cfg!(windows) { "Windows" } else { "macOS" };

/// The per-user folder that holds the application's own data folders
/// (`WVU Bioinstrumentation Studio`, `WVU-BMEG`).
///
/// - Windows: `%LOCALAPPDATA%`, as in every earlier version.
/// - macOS: `~/Library/Application Support`. A `LOCALAPPDATA` variable, when
///   set, takes its place, so a development run and `runtime_smoke` can point
///   the application at a disposable folder the same way on both systems.
pub fn local_app_data_root() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        std::env::var_os("LOCALAPPDATA").map(PathBuf::from)
    }
    #[cfg(not(windows))]
    {
        std::env::var_os("LOCALAPPDATA")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
            .or_else(|| user_home().map(|home| home.join("Library").join("Application Support")))
    }
}

/// The user's home folder: `%USERPROFILE%` on Windows, `$HOME` elsewhere.
pub fn user_home() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        std::env::var_os("USERPROFILE").map(PathBuf::from)
    }
    #[cfg(not(windows))]
    {
        std::env::var_os("HOME")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
    }
}

/// The user's Documents folder on macOS (`~/Documents`). Windows asks the
/// shell for its Known Folder instead (`project_paths::known_documents_folder`).
#[cfg(not(windows))]
pub fn documents_folder() -> Option<PathBuf> {
    user_home()
        .map(|home| home.join("Documents"))
        .filter(|path| path.is_absolute())
}

/// The operating system's serial ports, each listed once.
///
/// macOS lists every serial device twice: `/dev/cu.*` (the "callout" device
/// that applications open) and `/dev/tty.*` (the "dial-in" device, whose open
/// waits for a carrier signal). Arduino CLI reports only `cu.*`, and counting
/// both would make one board look like two, so `tty.*` is left out. Windows
/// lists each COM port once; its list is returned unchanged.
pub fn serial_ports() -> serialport::Result<Vec<serialport::SerialPortInfo>> {
    let ports = serialport::available_ports()?;
    Ok(ports
        .into_iter()
        .filter(|port| !is_duplicate_serial_device(&port.port_name))
        .collect())
}

/// Whether the operating system lists this device a second time under
/// another name (`/dev/tty.*` on macOS; see `serial_ports`).
pub fn is_duplicate_serial_device(port_name: &str) -> bool {
    cfg!(target_os = "macos") && port_name.starts_with("/dev/tty.")
}

/// Whether Intel (x86_64) programs can run. The bundled compiler and bossac
/// have no Apple Silicon build, so on Apple Silicon they need Rosetta 2.
/// Always true on Windows and on Intel Macs.
pub fn intel_programs_can_run() -> bool {
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    {
        // `arch -x86_64` fails when Rosetta is not installed. /usr/bin/true
        // is a universal binary, so this starts its Intel half and nothing else.
        std::process::Command::new("/usr/bin/arch")
            .args(["-x86_64", "/usr/bin/true"])
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status()
            .is_ok_and(|status| status.success())
    }
    #[cfg(not(all(target_os = "macos", target_arch = "aarch64")))]
    {
        true
    }
}

/// The nearest existing folder at or above `path` (`path` itself if it
/// exists). Used to ask the file system about a folder that may not exist yet.
pub fn nearest_existing_ancestor(path: &Path) -> Option<&Path> {
    path.ancestors().find(|candidate| candidate.exists())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_macos_dial_in_devices_are_duplicates() {
        assert!(!is_duplicate_serial_device("COM5"));
        assert!(!is_duplicate_serial_device("/dev/cu.usbmodem1101"));
        assert_eq!(
            is_duplicate_serial_device("/dev/tty.usbmodem1101"),
            cfg!(target_os = "macos")
        );
    }

    #[test]
    fn the_nearest_existing_ancestor_is_found() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("a").join("b");
        assert_eq!(nearest_existing_ancestor(&missing), Some(dir.path()));
        assert_eq!(nearest_existing_ancestor(dir.path()), Some(dir.path()));
    }

    #[cfg(not(windows))]
    #[test]
    fn the_macos_documents_folder_is_in_the_home_folder() {
        if let (Some(home), Some(documents)) = (user_home(), documents_folder()) {
            assert_eq!(documents, home.join("Documents"));
        }
    }
}
