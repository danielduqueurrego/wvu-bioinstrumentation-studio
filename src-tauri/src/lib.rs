pub mod acquisition;
pub mod app_dirs;
pub mod app_log;
pub mod arduino_cli;
pub mod arduino_runtime;
pub mod board_scan;
pub mod calibration;
pub mod firmware_workflow;
pub mod profiles;
pub mod project_paths;
pub mod protocol;
pub mod recording;
pub mod reference_firmware;
pub mod serial_lease;
pub mod session;

use serde::Serialize;
use serial_lease::SerialOwner;
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicU8, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};
use tauri::{Emitter, Manager, WindowEvent};

struct AppState {
    /// Exactly one controller owns the acquisition-session lifecycle. It has no frontend serial handle.
    session: session::SessionController,
    /// One firmware workflow coordinates CLI jobs with the same serial-session boundary.
    firmware: firmware_workflow::FirmwareWorkflow,
    /// Lab definitions are independent of firmware restoration and bind every recording.
    profiles: profiles::ProfileStore,
    /// Student-facing local calibration presets. They never modify a locked profile.
    calibrations: calibration::CalibrationStore,
    /// Window-close progress (`CLOSE_*`): closing during a recording first
    /// saves it, and repeated close clicks never start a second save.
    closing: Arc<AtomicU8>,
}

/// No close is in progress.
const CLOSE_IDLE: u8 = 0;
/// The window asked to close during a recording, which is being saved first.
const CLOSE_SAVING: u8 = 1;
/// The recording was saved; the next close request is allowed.
const CLOSE_READY: u8 = 2;
/// After the recording worker has been joined, how long the close waits for
/// the session to report that it is no longer recording.
const CLOSE_SETTLE_LIMIT: Duration = Duration::from_secs(120);
/// Sent to the page when a close request was refused or deferred.
const CLOSE_BLOCKED_EVENT: &str = "close-blocked";

#[derive(Clone, Serialize)]
struct CloseBlocked {
    reason: &'static str,
    message: &'static str,
}

#[derive(serde::Deserialize)]
struct StartProfileHardwareRequest {
    port: String,
    project_folder: String,
    output_folder: String,
    duration: recording::RecordingDuration,
    profile_id: String,
    /// The lab revision the page showed; Start refuses any other revision.
    profile_version: String,
    bench_notice_acknowledged: bool,
    recording_note: String,
    calibration: Option<calibration::RecordingCalibration>,
}

/// Inputs for the pre-Start storage estimate. Field names match the start
/// requests so the frontend can send the same values.
#[derive(serde::Deserialize)]
struct EstimateRecordingStorageRequest {
    profile_id: String,
    duration: recording::RecordingDuration,
    calibration: Option<calibration::RecordingCalibration>,
    /// When given, the free space in this Project folder is reported too.
    #[serde(default)]
    project_folder: Option<String>,
}

/// The storage estimate plus the free space now available in the Project
/// folder, so the page can show both before Start.
#[derive(Serialize)]
struct RecordingStorageEstimateResponse {
    #[serde(flatten)]
    estimate: session::RecordingStorageEstimate,
    /// `None` when no Project folder was given or its free space is unknown
    /// (for example a disconnected removable drive).
    available_free_bytes: Option<u64>,
}

#[derive(serde::Deserialize)]
struct StartProfileSimulatorRequest {
    project_folder: String,
    output_folder: String,
    duration: recording::RecordingDuration,
    profile_id: String,
    /// The lab revision the page showed; Start refuses any other revision.
    profile_version: String,
    bench_notice_acknowledged: bool,
    recording_note: String,
    calibration: Option<calibration::RecordingCalibration>,
}

/// A concise, structured failure returned only when a recording cannot enter the
/// session worker.  Asynchronous transport failures remain on `SessionStatus`,
/// where their exact detail is retained in `last_error`.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct StartRecordingFailure {
    stage: &'static str,
    code: &'static str,
    user_message: std::borrow::Cow<'static, str>,
    technical_detail: String,
}

impl StartRecordingFailure {
    fn new(
        stage: &'static str,
        code: &'static str,
        user_message: impl Into<std::borrow::Cow<'static, str>>,
        technical_detail: impl ToString,
    ) -> Self {
        let user_message = user_message.into();
        let technical_detail = technical_detail.to_string();
        app_log::record(
            "WARN",
            &format!("START_FAIL stage={stage} code={code} detail={technical_detail}"),
        );
        Self {
            stage,
            code,
            user_message,
            technical_detail,
        }
    }

    /// Another operation owns the board, or the session is still saving.
    fn busy(error: session::SessionError) -> Self {
        let user_message = match &error {
            session::SessionError::Busy(busy) => busy.message(),
            _ => "The Arduino is busy. Wait for the current operation to finish and try again.",
        };
        Self::new("CLAIM_SERIAL", "session_busy", user_message, error)
    }

    /// A failure while the session prepares the recording. A refused request
    /// (for example an oversized lab header) carries its own student text.
    fn session_start(error: session::SessionError) -> Self {
        let user_message = match &error {
            session::SessionError::InvalidRequest(message) => *message,
            session::SessionError::Busy(busy) => busy.message(),
            _ => "The recording could not be prepared. Try again. If it continues, open Advanced details and share the information with your instructor.",
        };
        Self::new("INITIALIZE_SESSION", "session_start", user_message, error)
    }
}

/// The selected lab's own duration rules (allowed modes and the custom
/// minimum), enforced here as well as in the page.
fn check_lab_duration(
    profile: &profiles::AcquisitionProfile,
    duration: &recording::RecordingDuration,
) -> Result<(), StartRecordingFailure> {
    match profile.acquisition.duration_refusal(duration) {
        Some(message) => Err(StartRecordingFailure::new(
            "CHECK_DURATION",
            "duration_not_allowed",
            message.clone(),
            format!(
                "lab {} {} refused duration {}: {message}",
                profile.profile_id,
                profile.profile_version,
                duration.label()
            ),
        )),
        None => Ok(()),
    }
}

/// Start records exactly the lab revision the page showed. A catalog change
/// after the page loaded the lab (Retire, Reset, Import, or another window)
/// would otherwise record a different configuration from the one on screen.
fn check_lab_version(
    profile: &profiles::AcquisitionProfile,
    requested_version: &str,
) -> Result<(), StartRecordingFailure> {
    if profile.profile_version == requested_version {
        return Ok(());
    }
    Err(StartRecordingFailure::new(
        "LOAD_LAB",
        "lab_changed",
        "The selected lab changed after this page loaded it (for example in Manage Labs). The lab list was reloaded; check the lab settings, then start the recording again.",
        format!(
            "lab {} is active at version {}, but the page requested version {requested_version}",
            profile.profile_id, profile.profile_version
        ),
    ))
}

/// Every board command runs off the main thread; a task that cannot run is
/// reported like any other start failure.
fn start_task_failure(error: impl ToString) -> StartRecordingFailure {
    StartRecordingFailure::new(
        "START_TASK",
        "start_task",
        "The recording could not be prepared. Try again. If it continues, open Advanced details and share the information with your instructor.",
        error,
    )
}

#[derive(Serialize)]
struct RecentPoint {
    sequence: u32,
    timestamp_us: u64,
    values: Vec<u16>,
    status_flags: u16,
}

/// `cli_path` is a development override only. A release build ignores it
/// here (and `discover` would refuse it too): the webview never chooses an
/// executable to run. The UI calls this without arguments.
#[tauri::command]
async fn list_boards(cli_path: Option<String>) -> Result<Vec<arduino_cli::BoardInfo>, String> {
    let cli_path = cli_path.filter(|_| cfg!(debug_assertions));
    tauri::async_runtime::spawn_blocking(move || {
        let override_path = cli_path.as_deref().map(PathBuf::from);
        connected_boards(override_path.as_deref())
    })
    .await
    .map_err(|error| format!("board discovery task failed: {error}"))?
}

/// The UNO R4 WiFi boards connected now, as Arduino CLI reports them.
#[cfg(not(target_os = "macos"))]
fn connected_boards(
    cli_override: Option<&std::path::Path>,
) -> Result<Vec<arduino_cli::BoardInfo>, String> {
    let cli = arduino_cli::ArduinoCli::discover(cli_override).map_err(|error| error.to_string())?;
    cli.boards().map_err(|error| error.to_string())
}

/// The UNO R4 WiFi boards connected now, from the USB serial-port list: the
/// macOS version includes no Arduino tools.
#[cfg(target_os = "macos")]
fn connected_boards(
    _cli_override: Option<&std::path::Path>,
) -> Result<Vec<arduino_cli::BoardInfo>, String> {
    board_scan::usb_boards()
        .map_err(|error| format!("The list of connected boards could not be read: {error}"))
}

/// The system, and whether this version includes the Arduino tools that
/// Restore WVU Firmware and Repair Arduino tools need (the Mac version does
/// not). `src/lib/platform.ts` mirrors it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
struct PlatformInfo {
    os: &'static str,
    firmware_tools_available: bool,
}

const PLATFORM_INFO: PlatformInfo = PlatformInfo {
    os: if cfg!(windows) {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    },
    firmware_tools_available: !cfg!(target_os = "macos"),
};

/// The page reads this once at startup. The first call is logged as
/// `FRONTEND_READY`: the page loaded and reached the backend (the macOS
/// build job waits for that line).
#[tauri::command]
fn get_platform_info() -> PlatformInfo {
    static READY: std::sync::Once = std::sync::Once::new();
    READY.call_once(|| {
        app_log::record(
            "INFO",
            &format!(
                "FRONTEND_READY version={} os={} arch={}",
                env!("CARGO_PKG_VERSION"),
                PLATFORM_INFO.os,
                std::env::consts::ARCH
            ),
        );
    });
    PLATFORM_INFO
}

/// Tool preparation and repair reject with `ArduinoToolsFailure` (title,
/// explanation, recommended action), never with a raw I/O string.
#[tauri::command]
async fn prepare_arduino_runtime(
    app: tauri::AppHandle,
) -> Result<arduino_runtime::RuntimeStatus, arduino_runtime::ArduinoToolsFailure> {
    if cfg!(target_os = "macos") {
        return Err(arduino_runtime::ArduinoToolsFailure::not_included());
    }
    tauri::async_runtime::spawn_blocking(move || {
        let status = arduino_runtime::prepare_runtime(&app).map_err(|error| {
            app_log::record(
                "WARN",
                &format!("ARDUINO_TOOLS_PREPARE_FAIL detail={error}"),
            );
            error.failure()
        })?;
        probe_tool_versions();
        Ok(status)
    })
    .await
    .map_err(|error| {
        arduino_runtime::ArduinoToolsFailure::task_failure(format!(
            "Arduino tool preparation task failed: {error}"
        ))
    })?
}

/// Probe the tool versions once per run, now that the tools exist.
/// Recordings reuse them; a failure only makes provenance unavailable.
fn probe_tool_versions() {
    if let Err(error) = arduino_cli::cached_tool_versions() {
        app_log::record("WARN", &format!("TOOL_VERSIONS_UNAVAILABLE detail={error}"));
    }
}

/// Repair Arduino tools: extracts the included offline tools again (it never
/// downloads anything). Allowed in both student and instructor mode.
#[tauri::command]
async fn repair_arduino_runtime(
    app: tauri::AppHandle,
    state: tauri::State<'_, AppState>,
) -> Result<arduino_runtime::RuntimeStatus, arduino_runtime::ArduinoToolsFailure> {
    if cfg!(target_os = "macos") {
        return Err(arduino_runtime::ArduinoToolsFailure::not_included());
    }
    let session = state.session.clone();
    tauri::async_runtime::spawn_blocking(move || repair_tools(&app, &session))
        .await
        .map_err(|error| {
            arduino_runtime::ArduinoToolsFailure::task_failure(format!(
                "Arduino tool repair task failed: {error}"
            ))
        })?
}

fn repair_tools(
    app: &tauri::AppHandle,
    session: &session::SessionController,
) -> Result<arduino_runtime::RuntimeStatus, arduino_runtime::ArduinoToolsFailure> {
    // Start, Verify, Retry connection, and Restore all run the tools being
    // replaced and all claim this lease, so none can run during the repair
    // (and a repair waits for none of them: it is refused instead).
    // A failed repair says whether the tools already in use are still in
    // place, so the page does not mark working tools as failed.
    let _lease = session
        .claim_serial(SerialOwner::ToolRepair)
        .map_err(|error| {
            arduino_runtime::ArduinoToolsFailure::busy(&error.to_string()).after_failed_repair()
        })?;
    app_log::record("INFO", "ARDUINO_TOOLS_REPAIR_BEGIN");
    let status = arduino_runtime::repair_runtime(app).map_err(|error| {
        let failure = error.failure().after_failed_repair();
        app_log::record(
            "WARN",
            &format!(
                "ARDUINO_TOOLS_REPAIR_FAIL detail={error} previous_runtime_kept={}",
                failure.previous_runtime_kept
            ),
        );
        failure
    })?;
    probe_tool_versions();
    app_log::record("INFO", "ARDUINO_TOOLS_REPAIR_OK");
    Ok(status)
}

#[tauri::command]
fn get_project_folder() -> Result<project_paths::ProjectFolderSettings, String> {
    project_paths::load_project_folder()
}

#[tauri::command]
fn set_project_folder(
    project_folder: String,
) -> Result<project_paths::ProjectFolderSettings, String> {
    project_paths::save_project_folder(&project_folder)
}

/// Show in folder: opens File Explorer with a finished recording file
/// selected. Only an existing file inside the current Project folder is
/// accepted (both paths are canonicalized first); nothing is created,
/// written, or deleted. It touches no port and never affects acquisition.
#[tauri::command]
async fn reveal_recording_file(path: String) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(move || reveal_file(&path))
        .await
        .map_err(|error| format!("Show in folder could not run: {error}"))?
}

fn reveal_file(path: &str) -> Result<(), String> {
    let settings = project_paths::load_project_folder()?;
    let file = project_paths::checked_file_in_project_folder(path, &settings.project_folder)
        .inspect_err(|error| {
            app_log::record("WARN", &format!("REVEAL_FILE_REFUSED detail={error}"));
        })?;
    open_explorer_selecting(&project_paths::explorer_path(&file))
}

/// `explorer.exe /select,"<file>"`, started with the hidden-process helper
/// (`CREATE_NO_WINDOW`) from the Windows folder rather than a PATH search.
/// The quotes are written explicitly because Explorer parses its own command
/// line; a Windows path cannot contain a quotation mark.
#[cfg(windows)]
fn open_explorer_selecting(file: &std::path::Path) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    let windows_folder = std::env::var_os("SystemRoot")
        .or_else(|| std::env::var_os("windir"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(r"C:\Windows"));
    let mut command = arduino_cli::hidden_command(&windows_folder.join("explorer.exe"));
    command.raw_arg(format!("/select,\"{}\"", file.display()));
    let mut child = command
        .spawn()
        .map_err(|error| format!("File Explorer could not be opened: {error}"))?;
    // Explorer hands the request to the running shell and exits; its exit
    // code is not meaningful, so it is only collected.
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    Ok(())
}

/// `open -R <file>`: Finder shows the file selected in its folder.
#[cfg(target_os = "macos")]
fn open_explorer_selecting(file: &std::path::Path) -> Result<(), String> {
    let mut child = std::process::Command::new("/usr/bin/open")
        .arg("-R")
        .arg(file)
        .spawn()
        .map_err(|error| format!("Finder could not be opened: {error}"))?;
    // `open` hands the request to Finder and exits; it is only collected.
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    Ok(())
}

#[cfg(not(any(windows, target_os = "macos")))]
fn open_explorer_selecting(_file: &std::path::Path) -> Result<(), String> {
    Err("Show in folder is not available on this system.".into())
}

/// Browser-side chart failures must never influence the acquisition controller.
/// Retain a bounded diagnostic event so an instructor can distinguish a display
/// issue from a serial/protocol session failure.
#[tauri::command]
fn record_frontend_plot_error(stage: String, detail: String) {
    let stage: String = stage.replace(['\r', '\n'], " ").chars().take(64).collect();
    let detail: String = detail
        .replace(['\r', '\n'], " ")
        .chars()
        .take(1_000)
        .collect();
    app_log::record(
        "WARN",
        &format!("PLOT_RENDER_FAIL stage={stage} detail={detail}"),
    );
}

#[tauri::command]
async fn firmware_environment(
    state: tauri::State<'_, AppState>,
) -> Result<firmware_workflow::FirmwareEnvironmentStatus, String> {
    let firmware = state.firmware.clone();
    tauri::async_runtime::spawn_blocking(move || firmware.environment())
        .await
        .map_err(|error| format!("firmware environment task failed: {error}"))
}

/// Firmware commands return `FirmwareFailure` itself as the error, so the
/// frontend receives its title, explanation, and recommended action.
#[tauri::command]
async fn restore_wvu_reference_firmware(
    state: tauri::State<'_, AppState>,
    request: firmware_workflow::RestoreReferenceRequest,
) -> Result<firmware_workflow::FirmwareJobStatus, firmware_workflow::FirmwareFailure> {
    let firmware = state.firmware.clone();
    // Board discovery runs Arduino CLI, so it stays off the main thread.
    tauri::async_runtime::spawn_blocking(move || firmware.start_restore_reference(request))
        .await
        .map_err(|error| {
            firmware_workflow::FirmwareFailure::task_failure(format!(
                "firmware restore task failed: {error}"
            ))
        })?
}

#[tauri::command]
fn cancel_firmware_job(
    state: tauri::State<'_, AppState>,
) -> Result<firmware_workflow::FirmwareWorkflowStatus, firmware_workflow::FirmwareFailure> {
    state.firmware.cancel_active_job()
}

#[tauri::command]
fn get_firmware_workflow_status(
    state: tauri::State<'_, AppState>,
) -> Result<firmware_workflow::FirmwareWorkflowStatus, firmware_workflow::FirmwareFailure> {
    state.firmware.status()
}

#[tauri::command]
async fn verify_wvu_reference_firmware(
    state: tauri::State<'_, AppState>,
    port: String,
) -> Result<firmware_workflow::FirmwareVerification, firmware_workflow::FirmwareFailure> {
    let firmware = state.firmware.clone();
    tauri::async_runtime::spawn_blocking(move || firmware.verify_existing_reference(port))
        .await
        .map_err(|error| {
            firmware_workflow::FirmwareFailure::task_failure(format!(
                "firmware verification task failed: {error}"
            ))
        })?
}

#[tauri::command]
fn list_acquisition_profiles(
    state: tauri::State<'_, AppState>,
) -> Result<Vec<profiles::AcquisitionProfile>, String> {
    state.profiles.list().map_err(|error| error.to_string())
}

#[tauri::command]
fn list_instructor_labs(
    state: tauri::State<'_, AppState>,
) -> Result<Vec<profiles::LabListEntry>, String> {
    state.profiles.list_all().map_err(|error| error.to_string())
}

#[tauri::command]
fn begin_lab_edit(
    state: tauri::State<'_, AppState>,
    profile_id: String,
) -> Result<profiles::AcquisitionProfile, String> {
    state
        .profiles
        .begin_lab_edit(&profile_id)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn duplicate_lab(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    lab_id: String,
) -> Result<profiles::AcquisitionProfile, String> {
    state
        .profiles
        .duplicate_lab(&profile_id, &lab_id)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn create_blank_simultaneous_lab(
    state: tauri::State<'_, AppState>,
    lab_id: String,
) -> Result<profiles::AcquisitionProfile, String> {
    state
        .profiles
        .create_blank_simultaneous_lab(&lab_id)
        .map_err(|error| error.to_string())
}

/// Lab catalog writes wait for the cross-process catalog lock (up to a few
/// seconds while another window writes) and flush to disk, so, like the board
/// commands, they run off the main thread. Argument names are unchanged.
async fn catalog_task<T, F>(work: F) -> Result<T, String>
where
    T: Send + 'static,
    F: FnOnce() -> Result<T, profiles::ProfileError> + Send + 'static,
{
    tauri::async_runtime::spawn_blocking(move || work().map_err(|error| error.to_string()))
        .await
        .map_err(|error| format!("lab catalog task failed: {error}"))?
}

#[tauri::command]
async fn save_lab_draft(
    state: tauri::State<'_, AppState>,
    draft: profiles::AcquisitionProfile,
    base_version: Option<String>,
    request_id: String,
) -> Result<profiles::AcquisitionProfile, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.save_lab_draft(draft, base_version, request_id)).await
}

#[tauri::command]
async fn restore_retired_lab(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    profile_version: String,
) -> Result<profiles::AcquisitionProfile, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.restore_retired(&profile_id, &profile_version)).await
}

#[tauri::command]
async fn restore_course_default_lab(
    state: tauri::State<'_, AppState>,
    profile_id: String,
) -> Result<profiles::AcquisitionProfile, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.restore_course_default(&profile_id)).await
}

#[tauri::command]
async fn set_active_lab_version(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    profile_version: String,
) -> Result<profiles::AcquisitionProfile, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.set_active_version(&profile_id, &profile_version)).await
}

/// Returns where the pre-reset copy of the catalog was kept (additive: the
/// page previously ignored the empty result).
#[tauri::command]
async fn reset_local_lab_customizations(
    state: tauri::State<'_, AppState>,
) -> Result<profiles::LabResetOutcome, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.reset_local_customizations()).await
}

/// Lab catalog health plus unreadable calibration presets, for the notice in
/// the Lab panel. Read-only and available in Student mode.
#[derive(Serialize)]
struct CatalogStatusResponse {
    #[serde(flatten)]
    catalog: profiles::CatalogStatus,
    calibration_issues: Vec<String>,
}

#[tauri::command]
fn get_catalog_status(state: tauri::State<'_, AppState>) -> Result<CatalogStatusResponse, String> {
    Ok(CatalogStatusResponse {
        catalog: state
            .profiles
            .catalog_status()
            .map_err(|error| error.to_string())?,
        calibration_issues: state.calibrations.load_issues(),
    })
}

#[tauri::command]
fn get_profile_mode(state: tauri::State<'_, AppState>) -> Result<profiles::ProfileMode, String> {
    state.profiles.mode().map_err(|error| error.to_string())
}

#[tauri::command]
fn set_profile_mode(
    state: tauri::State<'_, AppState>,
    mode: profiles::ProfileMode,
    acknowledgement: bool,
) -> Result<profiles::ProfileMode, String> {
    state
        .profiles
        .set_mode(mode, acknowledgement)
        .map_err(|error| error.to_string())
}

#[tauri::command]
async fn retire_profile(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    profile_version: String,
) -> Result<(), String> {
    let store = state.profiles.clone();
    catalog_task(move || store.retire(&profile_id, &profile_version)).await
}

#[tauri::command]
async fn export_profile_package(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    profile_version: String,
    destination: String,
) -> Result<(), String> {
    let store = state.profiles.clone();
    catalog_task(move || {
        store.export_profile(&profile_id, &profile_version, &PathBuf::from(destination))
    })
    .await
}

#[tauri::command]
async fn import_profile_package(
    state: tauri::State<'_, AppState>,
    source: String,
) -> Result<profiles::AcquisitionProfile, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.import_profile(&PathBuf::from(source))).await
}

/// Lab Manager "Save as course default file…" (Instructor mode, enforced by
/// the store). Writes a factory lab file; the catalog is not changed.
#[tauri::command]
async fn export_course_default_file(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    profile_version: String,
    destination: String,
) -> Result<profiles::CourseDefaultExport, String> {
    let store = state.profiles.clone();
    catalog_task(move || {
        store.export_course_default(&profile_id, &profile_version, &PathBuf::from(destination))
    })
    .await
}

/// "Install lab file…": reads a lab file and reports what installing it
/// would do. Read-only; available in Student and Instructor mode.
#[tauri::command]
async fn inspect_lab_file(
    state: tauri::State<'_, AppState>,
    source: String,
) -> Result<profiles::LabFileSummary, String> {
    let store = state.profiles.clone();
    catalog_task(move || store.inspect_lab_file(&PathBuf::from(source))).await
}

/// "Install lab file…": installs a lab file in Student or Instructor mode.
/// Refused while a recording runs; a session state that cannot be read is
/// treated as recording.
#[tauri::command]
async fn install_lab_file(
    state: tauri::State<'_, AppState>,
    source: String,
) -> Result<profiles::AcquisitionProfile, String> {
    let recording_active = state.session.recording_active().unwrap_or(true);
    let store = state.profiles.clone();
    catalog_task(move || store.install_lab_file(&PathBuf::from(source), recording_active)).await
}

#[tauri::command]
fn list_calibrations(
    state: tauri::State<'_, AppState>,
    profile_id: String,
    channel_id: String,
) -> Result<Vec<calibration::CalibrationPreset>, String> {
    state
        .calibrations
        .list(&profile_id, &channel_id)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn save_calibration(
    state: tauri::State<'_, AppState>,
    calibration: calibration::CalibrationPreset,
) -> Result<calibration::CalibrationPreset, String> {
    state
        .calibrations
        .save(calibration)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn delete_calibration(
    state: tauri::State<'_, AppState>,
    calibration_id: String,
) -> Result<(), String> {
    state
        .calibrations
        .delete(&calibration_id)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn fit_xgzp_calibration(
    request: calibration::XgzpFitRequest,
) -> Result<calibration::XgzpFit, String> {
    calibration::fit_xgzp_from_recording(&request).map_err(|error| error.to_string())
}

#[tauri::command]
fn fit_manual_linear_calibration(
    points: Vec<calibration::CalibrationPoint>,
) -> Result<calibration::LinearFit, String> {
    calibration::fit_linear(&points).map_err(|error| error.to_string())
}

fn checked_recording_calibration(
    profile: &profiles::AcquisitionProfile,
    calibration: calibration::RecordingCalibration,
) -> Result<calibration::RecordingCalibration, String> {
    calibration.validate().map_err(|error| error.to_string())?;
    let mut calibrated_channels = std::collections::BTreeSet::new();
    for preset in &calibration.active_calibrations {
        // Readers pick the first preset for a channel, so a second one would
        // be silently ignored (for example a fixed MPXV formula and a linear
        // fit on one channel).
        if !calibrated_channels.insert(preset.channel_id.as_str()) {
            return Err("a channel can have only one active calibration".into());
        }
        if preset.profile_id != profile.profile_id {
            return Err("a calibration can be used only with the profile that created it".into());
        }
        if !profile
            .acquisition
            .resolved_channels()
            .iter()
            .any(|channel| channel.id == preset.channel_id)
        {
            return Err(
                "a calibration can be used only with a channel in the selected profile".into(),
            );
        }
    }
    Ok(calibration)
}

/// The Start refusal for a recording calibration that cannot be used. An
/// out-of-range voltage names its own field (the ADC reference or the MPXV
/// sensor supply) instead of blaming the selected calibration.
fn calibration_start_failure(
    calibration: &calibration::RecordingCalibration,
    error: String,
) -> StartRecordingFailure {
    let (code, message) = if calibration::validate_voltage(calibration.adc_reference_v).is_err() {
        (
            "calibration_voltage",
            "The ADC reference voltage must be from 0.1 to 10 V. Correct it under Calibration & Units, then try again.",
        )
    } else if calibration::validate_voltage(calibration.mpxv_sensor_supply_v).is_err() {
        (
            "calibration_voltage",
            "The MPXV sensor supply voltage must be from 0.1 to 10 V. Correct it under Calibration & Units, then try again.",
        )
    } else {
        (
            "calibration",
            "The selected calibration cannot be used with this lab. Choose another calibration and try again.",
        )
    };
    StartRecordingFailure::new("CHECK_CALIBRATION", code, message, error)
}

/// Projected BMEG + CSV size and the free space a timed recording needs, so
/// it can be shown before Start, plus the Project folder's current free space.
/// It reads the lab catalog and the folder's free space only: no port, file,
/// folder creation, or acquisition command is touched. It runs off the main
/// thread because a network or removable drive can answer slowly.
#[tauri::command]
async fn estimate_recording_storage(
    state: tauri::State<'_, AppState>,
    request: EstimateRecordingStorageRequest,
) -> Result<RecordingStorageEstimateResponse, String> {
    let profiles = state.profiles.clone();
    tauri::async_runtime::spawn_blocking(move || estimate_storage(&profiles, request))
        .await
        .map_err(|error| format!("storage estimate task failed: {error}"))?
}

fn estimate_storage(
    profiles: &profiles::ProfileStore,
    request: EstimateRecordingStorageRequest,
) -> Result<RecordingStorageEstimateResponse, String> {
    let EstimateRecordingStorageRequest {
        profile_id,
        duration,
        calibration,
        project_folder,
    } = request;
    let profile = profiles
        .get_locked(&profile_id)
        .map_err(|error| error.to_string())?;
    let calibration = checked_recording_calibration(&profile, calibration.unwrap_or_default())?;
    Ok(RecordingStorageEstimateResponse {
        estimate: session::estimate_recording_storage(
            &profile.snapshot(false),
            &calibration,
            &duration,
        ),
        available_free_bytes: project_folder
            .as_deref()
            .and_then(project_paths::project_folder_free_space),
    })
}

#[tauri::command]
async fn start_profile_simulator_recording(
    state: tauri::State<'_, AppState>,
    request: StartProfileSimulatorRequest,
) -> Result<session::SessionStatus, StartRecordingFailure> {
    let session = state.session.clone();
    let profiles = state.profiles.clone();
    tauri::async_runtime::spawn_blocking(move || {
        start_simulator_recording(&session, &profiles, request)
    })
    .await
    .map_err(start_task_failure)?
}

fn start_simulator_recording(
    session: &session::SessionController,
    profiles: &profiles::ProfileStore,
    request: StartProfileSimulatorRequest,
) -> Result<session::SessionStatus, StartRecordingFailure> {
    let StartProfileSimulatorRequest {
        project_folder,
        output_folder,
        duration,
        profile_id,
        profile_version,
        bench_notice_acknowledged,
        recording_note,
        calibration,
    } = request;
    // The session (and the board) are claimed first, so a Verify, Retry, or
    // restore cannot change the session state while this start is prepared.
    let lease = session
        .claim_serial(SerialOwner::Session)
        .map_err(StartRecordingFailure::busy)?;
    let destination = project_paths::resolve_recording_destination(&project_folder, &output_folder)
        .map_err(|error| {
            StartRecordingFailure::new(
                "VALIDATE_PATHS",
                "recording_folder",
                "The recording folder is not writable. Choose another Project or Output folder before recording.",
                error,
            )
        })?;
    let profile = profiles.get_locked(&profile_id).map_err(|error| {
        StartRecordingFailure::new(
            "LOAD_LAB",
            "lab_unavailable",
            "The selected lab is not available. Choose the assigned lab and try again.",
            error,
        )
    })?;
    check_lab_version(&profile, &profile_version)?;
    check_lab_duration(&profile, &duration)?;
    let requested_calibration = calibration.unwrap_or_default();
    let calibration = checked_recording_calibration(&profile, requested_calibration.clone())
        .map_err(|error| calibration_start_failure(&requested_calibration, error))?;
    session.prepare_for_new_recording().map_err(|error| {
        StartRecordingFailure::new(
            "PREPARE_SESSION",
            "session_busy",
            "The Arduino is busy. Wait for the current operation to finish and try again.",
            error,
        )
    })?;
    session
        .start_simulator_leased(
            lease,
            profile.snapshot(bench_notice_acknowledged),
            session::RecordingStartOptions {
                duration,
                output_dir: destination.effective_folder,
                calibration,
                recording_path_context: Some(session::RecordingPathContext {
                    project_folder: destination.project_folder.to_string_lossy().into_owned(),
                    output_folder: destination.output_folder,
                }),
                recording_context: session::RecordingContext { recording_note },
            },
        )
        .map_err(StartRecordingFailure::session_start)
}

#[tauri::command]
async fn start_profile_hardware_recording(
    state: tauri::State<'_, AppState>,
    request: StartProfileHardwareRequest,
) -> Result<session::SessionStatus, StartRecordingFailure> {
    let session = state.session.clone();
    let firmware = state.firmware.clone();
    let profiles = state.profiles.clone();
    // Board discovery and session preparation run Arduino CLI and wait on
    // the previous worker, so they never block the window.
    tauri::async_runtime::spawn_blocking(move || {
        start_hardware_recording(&session, &firmware, &profiles, request)
    })
    .await
    .map_err(start_task_failure)?
}

fn start_hardware_recording(
    session: &session::SessionController,
    firmware: &firmware_workflow::FirmwareWorkflow,
    profiles: &profiles::ProfileStore,
    request: StartProfileHardwareRequest,
) -> Result<session::SessionStatus, StartRecordingFailure> {
    let StartProfileHardwareRequest {
        port,
        project_folder,
        output_folder,
        duration,
        profile_id,
        profile_version,
        bench_notice_acknowledged,
        recording_note,
        calibration,
    } = request;
    app_log::record(
        "INFO",
        &format!("START_REQUEST port={port} lab={profile_id} version={profile_version}"),
    );
    // Claimed before any check: no restore, Verify, or Retry can run between
    // the firmware check and the worker opening the port. The worker keeps the
    // lease until the recording is saved.
    let lease = session
        .claim_serial(SerialOwner::Session)
        .map_err(StartRecordingFailure::busy)?;
    app_log::record("INFO", "VALIDATE_PATHS_BEGIN");
    let destination = project_paths::resolve_recording_destination(&project_folder, &output_folder)
        .map_err(|error| {
            StartRecordingFailure::new(
                "VALIDATE_PATHS",
                "recording_folder",
                "The recording folder is not writable. Choose another Project or Output folder before recording.",
                error,
            )
        })?;
    app_log::record(
        "INFO",
        &format!(
            "VALIDATE_PATHS_OK destination={}",
            destination.effective_folder.display()
        ),
    );
    let profile = profiles.get_locked(&profile_id).map_err(|error| {
        StartRecordingFailure::new(
            "LOAD_LAB",
            "lab_unavailable",
            "The selected lab is not available. Choose the assigned lab and try again.",
            error,
        )
    })?;
    check_lab_version(&profile, &profile_version)?;
    check_lab_duration(&profile, &duration)?;
    if let Some(message) = profile.acquisition.firmware_configuration_issue() {
        return Err(StartRecordingFailure::new(
            "CHECK_LAB",
            "lab_unsupported_by_firmware",
            message,
            format!(
                "lab {} {} requests a configuration the WVU firmware does not accept",
                profile.profile_id, profile.profile_version
            ),
        ));
    }
    let firmware_allowed = firmware.is_acquisition_allowed(&port).map_err(|error| {
        StartRecordingFailure::new(
            "CHECK_FIRMWARE",
            "firmware_status",
            "WVU firmware is not ready. Verify or restore the firmware before recording.",
            error,
        )
    })?;
    if !firmware_allowed {
        return Err(StartRecordingFailure::new(
            "CHECK_FIRMWARE",
            "firmware_not_ready",
            "WVU firmware is not ready on this board. Select Verify Firmware, then try again.",
            "compatible WVU firmware was not verified on the selected port",
        ));
    }
    if !serialport::available_ports()
        .map_err(|error| {
            StartRecordingFailure::new(
                "SERIAL_ENUMERATE",
                "serial_enumeration",
                "The Arduino could not be opened. Reconnect it or click Refresh Board, then try again.",
                error,
            )
        })?
        .iter()
        .any(|candidate| candidate.port_name.eq_ignore_ascii_case(&port))
    {
        return Err(StartRecordingFailure::new(
            "SERIAL_ENUMERATE",
            "selected_port_missing",
            "The selected Arduino is no longer available. Reconnect it, then click Refresh Board.",
            format!("selected port {port} was not present in the operating-system serial-port list"),
        ));
    }
    app_log::record("INFO", "BOARD_DISCOVERY_BEGIN");
    // This is the only board scan for a Start; its serial number is reused as
    // recording provenance.
    let board = start_board_scan()?
        .into_iter()
        .find(|board| board.port.eq_ignore_ascii_case(&port))
        .ok_or_else(|| {
            StartRecordingFailure::new(
                "BOARD_DISCOVERY",
                "unsupported_board",
                "The selected board is no longer available. Reconnect the UNO R4 WiFi, then click Refresh Board.",
                format!("selected port {port} was not reported as an Arduino UNO R4 WiFi"),
            )
        })?;
    app_log::record("INFO", "BOARD_DISCOVERY_OK");
    let requested_calibration = calibration.unwrap_or_default();
    let calibration = checked_recording_calibration(&profile, requested_calibration.clone())
        .map_err(|error| calibration_start_failure(&requested_calibration, error))?;
    session.prepare_for_new_recording().map_err(|error| {
        StartRecordingFailure::new(
            "PREPARE_SESSION",
            "session_busy",
            "The Arduino is busy. Wait for the current operation to finish and try again.",
            error,
        )
    })?;
    app_log::record("INFO", "SERIAL_OPEN_BEGIN");
    session
        .start_serial_leased(
            lease,
            profile.snapshot(bench_notice_acknowledged),
            port,
            session::RecordingStartOptions {
                duration,
                output_dir: destination.effective_folder,
                calibration,
                recording_path_context: Some(session::RecordingPathContext {
                    project_folder: destination.project_folder.to_string_lossy().into_owned(),
                    output_folder: destination.output_folder,
                }),
                recording_context: session::RecordingContext { recording_note },
            },
            board.serial_number,
        )
        .map_err(StartRecordingFailure::session_start)
}

/// Start's board scan, with Start's failure categories.
#[cfg(not(target_os = "macos"))]
fn start_board_scan() -> Result<Vec<arduino_cli::BoardInfo>, StartRecordingFailure> {
    let cli = arduino_cli::ArduinoCli::discover(None).map_err(|error| {
        StartRecordingFailure::new(
            "BOARD_DISCOVERY",
            "arduino_tools",
            "Arduino tools need attention. Select Repair Arduino tools, then try again.",
            error,
        )
    })?;
    cli.boards().map_err(|error| {
        StartRecordingFailure::new(
            "BOARD_DISCOVERY",
            "board_scan",
            "The Arduino could not be confirmed. Reconnect it, then click Refresh Board.",
            error,
        )
    })
}

/// Start's board scan on macOS, from the USB serial-port list.
#[cfg(target_os = "macos")]
fn start_board_scan() -> Result<Vec<arduino_cli::BoardInfo>, StartRecordingFailure> {
    board_scan::usb_boards().map_err(|error| {
        StartRecordingFailure::new(
            "BOARD_DISCOVERY",
            "board_scan",
            "The Arduino could not be confirmed. Reconnect it, then click Refresh Board.",
            error,
        )
    })
}

/// Retry connection: a fresh protocol handshake on a discovered UNO R4 WiFi.
/// It never resets the board at 1200 bps and never uploads firmware.
#[tauri::command]
async fn retry_hardware_handshake(
    state: tauri::State<'_, AppState>,
    port: String,
) -> Result<session::HandshakeRetryResult, String> {
    let session = state.session.clone();
    tauri::async_runtime::spawn_blocking(move || retry_connection(&session, &port))
        .await
        .map_err(|error| format!("connection retry task failed: {error}"))?
}

fn retry_connection(
    session: &session::SessionController,
    port: &str,
) -> Result<session::HandshakeRetryResult, String> {
    if port.trim().is_empty() || port.contains('\0') {
        return Err("Select a detected Arduino UNO R4 WiFi, then try again.".into());
    }
    // Released when this function returns, on success, error, or panic.
    let _lease = session
        .claim_serial(SerialOwner::Retry)
        .map_err(|error| error.to_string())?;
    let board = connected_boards(None)?
        .into_iter()
        .find(|board| board.port.eq_ignore_ascii_case(port))
        .ok_or_else(|| {
            "The selected board is no longer detected. Select Refresh Board, then try again."
                .to_string()
        })?;
    session
        .retry_handshake(&board.port, session::FaultOrigin::Connection)
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn stop_recording(state: tauri::State<'_, AppState>) -> Result<session::SessionStatus, String> {
    state
        .session
        .request_stop()
        .map_err(|error| error.to_string())
}

/// Stores a short timestamped user annotation with the active recording. The worker owns the
/// raw stream; this command only appends bounded metadata and never emits a sample event.
#[tauri::command]
fn add_recording_marker(
    state: tauri::State<'_, AppState>,
    label: String,
) -> Result<recording::RecordingMarker, String> {
    state
        .session
        .add_marker(label)
        .map_err(|error| error.to_string())
}

/// Requests the stop and returns at once; the recording finishes saving on
/// its worker and polling shows the final state. An idle fault is cleared.
#[tauri::command]
async fn disconnect_session(
    state: tauri::State<'_, AppState>,
) -> Result<session::SessionStatus, String> {
    let session = state.session.clone();
    tauri::async_runtime::spawn_blocking(move || session.request_disconnect())
        .await
        .map_err(|error| format!("disconnect task failed: {error}"))?
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn get_session_status(state: tauri::State<'_, AppState>) -> Result<session::SessionStatus, String> {
    state.session.status().map_err(|error| error.to_string())
}

/// Bounded, display-only snapshot for a 20–30 Hz polling UI. The window and
/// render-point budget affect neither recording nor the raw BMEG writer.
#[tauri::command]
fn get_recent_display_data(
    state: tauri::State<'_, AppState>,
    window_seconds: Option<f64>,
    max_points: Option<usize>,
) -> Result<Vec<RecentPoint>, String> {
    state
        .session
        .recent_display_samples(
            window_seconds.unwrap_or(session::DEFAULT_DISPLAY_WINDOW_SECONDS),
            max_points.unwrap_or(session::MAX_DISPLAY_RENDER_POINTS),
        )
        .map_err(|error| error.to_string())
        .map(|samples| {
            samples
                .into_iter()
                .map(|sample| RecentPoint {
                    sequence: sample.sequence,
                    timestamp_us: sample.timestamp_us,
                    values: sample.counts,
                    status_flags: sample.status_flags,
                })
                .collect()
        })
}

#[derive(Debug, Eq, PartialEq)]
enum CloseDecision {
    /// Nothing needs to finish first.
    Allow,
    /// A firmware restore is running: the window stays open.
    RefuseDuringFirmwareJob,
    /// This close is already saving the recording: wait for it.
    AlreadySaving,
    /// Stop and save the recording, then close.
    SaveRecordingThenClose,
}

fn close_decision(firmware_job_active: bool, close_state: u8, recording: bool) -> CloseDecision {
    if firmware_job_active {
        return CloseDecision::RefuseDuringFirmwareJob;
    }
    match close_state {
        CLOSE_READY => CloseDecision::Allow,
        CLOSE_SAVING => CloseDecision::AlreadySaving,
        _ if recording => CloseDecision::SaveRecordingThenClose,
        _ => CloseDecision::Allow,
    }
}

fn notify_close_blocked(window: &tauri::Window, reason: &'static str, message: &'static str) {
    let _ = window.emit(CLOSE_BLOCKED_EVENT, CloseBlocked { reason, message });
}

/// Close-request policy.
///
/// A firmware restore is never interrupted by closing the window: its
/// Arduino tools would be ended and the board could be left part-way written.
/// The page is told why the window stayed open. During a recording the
/// recording is stopped and saved before the window closes, by exactly one
/// thread no matter how many times close is clicked.
///
/// A Verify Firmware or Retry connection handshake is a board check, not a
/// recording (`recording_active`), so the window closes normally during one:
/// a handshake never sends START, so the outputs stay LOW, and process exit
/// releases the port. A restore's verification step is covered by the
/// firmware-job refusal above.
fn handle_close_request(window: &tauri::Window, api: &tauri::CloseRequestApi) {
    let state = window.state::<AppState>();
    let decision = close_decision(
        state.firmware.has_active_job(),
        state.closing.load(Ordering::Acquire),
        matches!(state.session.recording_active(), Ok(true)),
    );
    match decision {
        CloseDecision::Allow => {}
        CloseDecision::RefuseDuringFirmwareJob => {
            api.prevent_close();
            // A save that finished just before a restore began no longer
            // authorizes closing; the next request is evaluated afresh.
            state.closing.store(CLOSE_IDLE, Ordering::Release);
            notify_close_blocked(
                window,
                "firmware_job",
                "WVU Firmware is being restored. The window stays open until the restore finishes; do not unplug the board.",
            );
        }
        CloseDecision::AlreadySaving => {
            api.prevent_close();
            notify_close_blocked(
                window,
                "saving_recording",
                "The recording is being saved. The window will close when saving finishes.",
            );
        }
        CloseDecision::SaveRecordingThenClose => {
            // Preventing close and finalizing first avoids abandoning a writer.
            api.prevent_close();
            if state
                .closing
                .compare_exchange(
                    CLOSE_IDLE,
                    CLOSE_SAVING,
                    Ordering::AcqRel,
                    Ordering::Acquire,
                )
                .is_err()
            {
                return;
            }
            notify_close_blocked(
                window,
                "saving_recording",
                "The recording is being saved. The window will close when saving finishes.",
            );
            let session = state.session.clone();
            let closing = Arc::clone(&state.closing);
            let closing_window = window.clone();
            std::thread::spawn(move || {
                let _ = session.request_stop_with_reason(recording::StopReason::ApplicationClose);
                let _ = session.wait_for_worker();
                // Normally already final once the worker is joined; this
                // covers a worker handle that another caller was joining.
                let settle_started = Instant::now();
                while matches!(session.recording_active(), Ok(true))
                    && settle_started.elapsed() < CLOSE_SETTLE_LIMIT
                {
                    std::thread::sleep(Duration::from_millis(50));
                }
                closing.store(CLOSE_READY, Ordering::Release);
                let _ = closing_window.close();
            });
        }
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    // The acquisition controller is intentionally shared with the firmware workflow:
    // an upload first releases this one serial owner before Arduino CLI opens the port.
    let session = session::SessionController::default();
    let firmware = firmware_workflow::FirmwareWorkflow::new(session.clone());
    let profiles = profiles::ProfileStore::default();
    let calibrations = calibration::CalibrationStore::default();

    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(AppState {
            session,
            firmware,
            profiles,
            calibrations,
            closing: Arc::new(AtomicU8::new(CLOSE_IDLE)),
        })
        .invoke_handler(tauri::generate_handler![
            get_platform_info,
            prepare_arduino_runtime,
            repair_arduino_runtime,
            get_project_folder,
            set_project_folder,
            reveal_recording_file,
            record_frontend_plot_error,
            list_boards,
            firmware_environment,
            restore_wvu_reference_firmware,
            cancel_firmware_job,
            get_firmware_workflow_status,
            verify_wvu_reference_firmware,
            list_acquisition_profiles,
            list_instructor_labs,
            begin_lab_edit,
            duplicate_lab,
            create_blank_simultaneous_lab,
            save_lab_draft,
            restore_retired_lab,
            restore_course_default_lab,
            set_active_lab_version,
            reset_local_lab_customizations,
            get_catalog_status,
            get_profile_mode,
            set_profile_mode,
            retire_profile,
            export_profile_package,
            import_profile_package,
            export_course_default_file,
            inspect_lab_file,
            install_lab_file,
            list_calibrations,
            save_calibration,
            delete_calibration,
            fit_xgzp_calibration,
            fit_manual_linear_calibration,
            estimate_recording_storage,
            start_profile_simulator_recording,
            start_profile_hardware_recording,
            retry_hardware_handshake,
            stop_recording,
            add_recording_marker,
            disconnect_session,
            get_session_status,
            get_recent_display_data
        ])
        .on_window_event(|window, event| {
            if let WindowEvent::CloseRequested { api, .. } = event {
                handle_close_request(window, api);
            }
        });
    #[cfg(target_os = "macos")]
    let result = builder
        .menu(macos_app::menu)
        .on_menu_event(macos_app::on_menu_event)
        .build(tauri::generate_context!())
        .map(|app| app.run(macos_app::on_run_event));
    #[cfg(not(target_os = "macos"))]
    let result = builder.run(tauri::generate_context!());
    result.unwrap_or_else(|error| {
        app_log::record_startup_failure(&error.to_string());
        eprintln!("WVU Bioinstrumentation Studio failed to start: {error}");
        show_startup_failure_dialog(&error.to_string());
    });
}

#[cfg(windows)]
fn show_startup_failure_dialog(error: &str) {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::UI::WindowsAndMessaging::{MessageBoxW, MB_ICONERROR, MB_OK};

    let message = format!(
        "WVU Bioinstrumentation Studio could not start.\n\n{error}\n\nA diagnostic entry was written to %LOCALAPPDATA%\\WVU Bioinstrumentation Studio\\logs\\application.log."
    );
    let to_wide = |text: &str| {
        OsStr::new(text)
            .encode_wide()
            .chain(std::iter::once(0))
            .collect::<Vec<u16>>()
    };
    let title = to_wide("WVU Bioinstrumentation Studio");
    let message = to_wide(&message);
    // This is only reached after Tauri failed before a window could be
    // created, so a native message box is the only actionable UI available.
    unsafe {
        MessageBoxW(
            std::ptr::null_mut(),
            message.as_ptr(),
            title.as_ptr(),
            MB_OK | MB_ICONERROR,
        );
    }
}

/// The macOS form of the startup-failure message: a critical alert through
/// `osascript`. The texts are passed as arguments, never as script source.
#[cfg(target_os = "macos")]
fn show_startup_failure_dialog(error: &str) {
    let message = format!(
        "{error}\n\nA diagnostic entry was written to ~/Library/Logs/WVU Bioinstrumentation Studio/application.log."
    );
    let _ = std::process::Command::new("/usr/bin/osascript")
        .args([
            "-e",
            "on run argv",
            "-e",
            "display alert (item 1 of argv) message (item 2 of argv) as critical",
            "-e",
            "end run",
            "WVU Bioinstrumentation Studio could not start.",
        ])
        .arg(message)
        .status();
}

#[cfg(not(any(windows, target_os = "macos")))]
fn show_startup_failure_dialog(_error: &str) {}

/// The macOS menu bar and quit handling.
///
/// Tauri's default macOS menu has the standard Quit item, which ends the
/// application without the close policy. This menu's Quit (⌘Q) closes the
/// main window instead, so a recording is stopped and saved first exactly as
/// when the window's close button is clicked (`handle_close_request`). The
/// Edit menu keeps ⌘C, ⌘V and the other editing shortcuts working in the page.
#[cfg(target_os = "macos")]
mod macos_app {
    use super::{close_decision, AppState, CloseDecision};
    use std::sync::atomic::Ordering;
    use tauri::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem, Submenu};
    use tauri::{AppHandle, Manager, RunEvent};

    const QUIT: &str = "quit";
    const MAIN_WINDOW: &str = "main";

    pub fn menu(app: &AppHandle) -> tauri::Result<Menu<tauri::Wry>> {
        let quit = MenuItem::with_id(
            app,
            QUIT,
            "Quit WVU Bioinstrumentation Studio",
            true,
            Some("CmdOrCtrl+Q"),
        )?;
        let application = Submenu::with_items(
            app,
            "WVU Bioinstrumentation Studio",
            true,
            &[
                &PredefinedMenuItem::about(app, None, None)?,
                &PredefinedMenuItem::separator(app)?,
                &PredefinedMenuItem::hide(app, None)?,
                &PredefinedMenuItem::hide_others(app, None)?,
                &PredefinedMenuItem::show_all(app, None)?,
                &PredefinedMenuItem::separator(app)?,
                &quit,
            ],
        )?;
        let edit = Submenu::with_items(
            app,
            "Edit",
            true,
            &[
                &PredefinedMenuItem::undo(app, None)?,
                &PredefinedMenuItem::redo(app, None)?,
                &PredefinedMenuItem::separator(app)?,
                &PredefinedMenuItem::cut(app, None)?,
                &PredefinedMenuItem::copy(app, None)?,
                &PredefinedMenuItem::paste(app, None)?,
                &PredefinedMenuItem::select_all(app, None)?,
            ],
        )?;
        let window = Submenu::with_items(
            app,
            "Window",
            true,
            &[
                &PredefinedMenuItem::minimize(app, None)?,
                &PredefinedMenuItem::maximize(app, None)?,
            ],
        )?;
        Menu::with_items(app, &[&application, &edit, &window])
    }

    /// Quit asks the main window to close, which applies the close policy.
    pub fn on_menu_event(app: &AppHandle, event: MenuEvent) {
        let id: &str = event.id().as_ref();
        if id != QUIT {
            return;
        }
        match app.get_webview_window(MAIN_WINDOW) {
            Some(window) => {
                let _ = window.close();
            }
            None => app.exit(0),
        }
    }

    /// Quit from the Dock or at logout asks to exit without closing the
    /// window first. While the close policy would not allow closing, the exit
    /// is prevented and the window is asked to close instead; once the
    /// recording is saved the window closes and the next request exits.
    pub fn on_run_event(app: &AppHandle, event: RunEvent) {
        let RunEvent::ExitRequested {
            code: None, api, ..
        } = event
        else {
            return;
        };
        let state = app.state::<AppState>();
        let decision = close_decision(
            state.firmware.has_active_job(),
            state.closing.load(Ordering::Acquire),
            matches!(state.session.recording_active(), Ok(true)),
        );
        if decision == CloseDecision::Allow {
            return;
        }
        api.prevent_exit();
        if let Some(window) = app.get_webview_window(MAIN_WINDOW) {
            let _ = window.close();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn closing_never_interrupts_a_firmware_restore() {
        for close_state in [CLOSE_IDLE, CLOSE_SAVING, CLOSE_READY] {
            for recording in [false, true] {
                assert_eq!(
                    close_decision(true, close_state, recording),
                    CloseDecision::RefuseDuringFirmwareJob
                );
            }
        }
    }

    #[test]
    fn closing_during_a_recording_saves_it_once_then_closes() {
        assert_eq!(
            close_decision(false, CLOSE_IDLE, false),
            CloseDecision::Allow
        );
        assert_eq!(
            close_decision(false, CLOSE_IDLE, true),
            CloseDecision::SaveRecordingThenClose
        );
        // Further clicks while saving start no second save thread.
        assert_eq!(
            close_decision(false, CLOSE_SAVING, true),
            CloseDecision::AlreadySaving
        );
        assert_eq!(
            close_decision(false, CLOSE_SAVING, false),
            CloseDecision::AlreadySaving
        );
        // The save thread's own close request goes through.
        assert_eq!(
            close_decision(false, CLOSE_READY, false),
            CloseDecision::Allow
        );
    }

    fn first_factory_lab() -> profiles::AcquisitionProfile {
        profiles::factory_lab("wvu.bmeg420l.general.analog.development.v2")
    }

    #[test]
    fn start_refuses_a_lab_revision_the_page_did_not_show() {
        let profile = first_factory_lab();
        assert!(check_lab_version(&profile, &profile.profile_version).is_ok());
        let refused = check_lab_version(&profile, "0.0.0-shown-before-reset")
            .err()
            .unwrap_or_else(|| panic!("a different revision must be refused"));
        assert_eq!(refused.stage, "LOAD_LAB");
        assert_eq!(refused.code, "lab_changed");
        assert!(refused.user_message.contains("changed"));
        assert!(refused
            .technical_detail
            .contains(profile.profile_version.as_str()));
        assert!(refused
            .technical_detail
            .contains("0.0.0-shown-before-reset"));
    }

    #[test]
    fn an_invalid_calibration_voltage_names_its_field() {
        let profile = first_factory_lab();
        let refusal = |adc_reference_v: f64, mpxv_sensor_supply_v: f64| {
            let calibration = calibration::RecordingCalibration {
                adc_reference_v,
                mpxv_sensor_supply_v,
                ..calibration::RecordingCalibration::default()
            };
            let error = checked_recording_calibration(&profile, calibration.clone())
                .err()
                .unwrap_or_else(|| panic!("an out-of-range voltage must be refused"));
            calibration_start_failure(&calibration, error)
        };
        let adc = refusal(0.0, 5.0);
        assert_eq!(adc.stage, "CHECK_CALIBRATION");
        assert_eq!(adc.code, "calibration_voltage");
        assert!(
            adc.user_message.contains("ADC reference voltage"),
            "{}",
            adc.user_message
        );
        let supply = refusal(5.0, 12.0);
        assert_eq!(supply.code, "calibration_voltage");
        assert!(
            supply.user_message.contains("MPXV sensor supply"),
            "{}",
            supply.user_message
        );
        assert!(!supply.user_message.contains("selected calibration"));

        // A calibration from another lab still blames the calibration.
        let mut foreign = calibration::RecordingCalibration::default();
        foreign.active_calibrations.push(
            calibration::fixed_mpxv_calibration("another.lab".into(), "mpxv".into(), 5.0, 5.0)
                .unwrap_or_else(|error| panic!("{error}")),
        );
        let error = checked_recording_calibration(&profile, foreign.clone())
            .err()
            .unwrap_or_else(|| panic!("a foreign calibration must be refused"));
        let other = calibration_start_failure(&foreign, error);
        assert_eq!(other.code, "calibration");
        assert!(other.user_message.contains("selected calibration"));
    }

    #[test]
    fn an_led_sequenced_lab_calibrates_its_channels_not_its_led_state_traces() {
        // Sequenced labs have real channels, so `resolved_channels` decides
        // calibration membership exactly as for simultaneous labs.
        let lab = profiles::sequenced_test_lab();
        let preset = |channel_id: &str| {
            let mut calibration = calibration::RecordingCalibration::default();
            calibration.active_calibrations.push(
                calibration::fixed_mpxv_calibration(
                    lab.profile_id.clone(),
                    channel_id.into(),
                    5.0,
                    5.0,
                )
                .unwrap_or_else(|error| panic!("{error}")),
            );
            calibration
        };
        assert!(checked_recording_calibration(&lab, preset("rx")).is_ok());
        assert!(checked_recording_calibration(&lab, preset("tx")).is_ok());
        for not_a_channel in ["red_rx", "led:0:rx", "led_state", "raw"] {
            assert!(
                checked_recording_calibration(&lab, preset(not_a_channel)).is_err(),
                "{not_a_channel}"
            );
        }
    }

    #[test]
    fn a_channel_may_have_only_one_active_calibration() {
        let blood_pressure = profiles::built_in_profiles()
            .unwrap_or_else(|error| panic!("{error}"))
            .into_iter()
            .find(|profile| profile.category == "course_blood_pressure")
            .unwrap_or_else(|| panic!("missing Blood Pressure lab"));
        let fixed = calibration::fixed_mpxv_calibration(
            blood_pressure.profile_id.clone(),
            "mpxv".into(),
            5.0,
            5.0,
        )
        .unwrap_or_else(|error| panic!("{error}"));
        let mut single = calibration::RecordingCalibration::default();
        single.active_calibrations.push(fixed.clone());
        assert!(checked_recording_calibration(&blood_pressure, single.clone()).is_ok());
        let mut duplicate = single;
        duplicate.active_calibrations.push(fixed);
        let error = checked_recording_calibration(&blood_pressure, duplicate)
            .err()
            .unwrap_or_else(|| panic!("two calibrations on one channel must be refused"));
        assert!(error.contains("only one active calibration"), "{error}");
    }

    #[test]
    fn start_requests_carry_the_profile_version_under_its_snake_case_name() {
        let simulator: StartProfileSimulatorRequest = serde_json::from_value(serde_json::json!({
            "project_folder": "C:\\BMEG",
            "output_folder": "",
            "duration": { "mode": "until_stopped" },
            "profile_id": "lab",
            "profile_version": "2.0.1",
            "bench_notice_acknowledged": false,
            "recording_note": "",
            "calibration": null
        }))
        .unwrap_or_else(|error| panic!("{error}"));
        assert_eq!(simulator.profile_version, "2.0.1");
        let hardware: StartProfileHardwareRequest = serde_json::from_value(serde_json::json!({
            "port": "COM5",
            "project_folder": "C:\\BMEG",
            "output_folder": "",
            "duration": { "mode": "timed", "seconds": 60 },
            "profile_id": "lab",
            "profile_version": "2.0.1",
            "bench_notice_acknowledged": false,
            "recording_note": "",
            "calibration": null
        }))
        .unwrap_or_else(|error| panic!("{error}"));
        assert_eq!(hardware.profile_version, "2.0.1");
        // A page that does not say which revision it showed cannot start.
        assert!(
            serde_json::from_value::<StartProfileSimulatorRequest>(serde_json::json!({
                "project_folder": "C:\\BMEG",
                "output_folder": "",
                "duration": { "mode": "until_stopped" },
                "profile_id": "lab",
                "bench_notice_acknowledged": false,
                "recording_note": "",
                "calibration": null
            }))
            .is_err()
        );
    }

    #[test]
    fn storage_estimate_reports_the_project_folder_free_space() {
        let dir = tempfile::tempdir().unwrap_or_else(|error| panic!("{error}"));
        let store = profiles::ProfileStore::with_root(dir.path().join("catalog"))
            .unwrap_or_else(|error| panic!("{error}"));
        let profile = first_factory_lab();
        let request = |project_folder: Option<String>| EstimateRecordingStorageRequest {
            profile_id: profile.profile_id.clone(),
            duration: recording::RecordingDuration::Timed { seconds: 60 },
            calibration: None,
            project_folder,
        };
        let with_folder = estimate_storage(
            &store,
            request(Some(dir.path().to_string_lossy().into_owned())),
        )
        .unwrap_or_else(|error| panic!("{error}"));
        assert!(with_folder.available_free_bytes.is_some());
        assert!(with_folder.estimate.projected_bytes.is_some());
        let serialized =
            serde_json::to_value(&with_folder).unwrap_or_else(|error| panic!("{error}"));
        // Flattened, so the page reads one object.
        assert!(serialized.get("projected_bytes").is_some());
        assert!(serialized.get("available_free_bytes").is_some());
        let without_folder =
            estimate_storage(&store, request(None)).unwrap_or_else(|error| panic!("{error}"));
        assert_eq!(without_folder.available_free_bytes, None);
        let relative = estimate_storage(&store, request(Some("relative\\folder".into())))
            .unwrap_or_else(|error| panic!("{error}"));
        assert_eq!(relative.available_free_bytes, None);
    }
}
