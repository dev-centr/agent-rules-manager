//! Single-instance wake and optional sign-in autostart.

use std::sync::atomic::{AtomicBool, Ordering};

use tauri::{AppHandle, Emitter, Manager};

static STARTED_IN_BACKGROUND: AtomicBool = AtomicBool::new(false);

pub fn set_started_in_background(v: bool) {
    STARTED_IN_BACKGROUND.store(v, Ordering::SeqCst);
}

/// Optional sign-in start: enabled only when explicitly turned on (1).
pub fn start_with_windows_from_pref(stored: Option<u32>) -> bool {
    matches!(stored, Some(1))
}

#[tauri::command]
pub fn started_in_background() -> bool {
    STARTED_IN_BACKGROUND.load(Ordering::SeqCst)
}

#[cfg(windows)]
mod win {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;

    use winreg::enums::HKEY_CURRENT_USER;
    use winreg::RegKey;

    const ERROR_ALREADY_EXISTS: u32 = 183;
    const INFINITE: u32 = 0xFFFF_FFFF;
    const WAKE_EVENT_NAME: &str = "Local\\AgentRulesManagerWake";

    #[link(name = "kernel32")]
    extern "system" {
        fn CreateEventW(
            lpEventAttributes: *mut core::ffi::c_void,
            bManualReset: i32,
            bInitialState: i32,
            lpName: *const u16,
        ) -> isize;
        fn SetEvent(hEvent: isize) -> i32;
        fn WaitForSingleObject(hHandle: isize, dwMilliseconds: u32) -> u32;
        fn CloseHandle(hObject: isize) -> i32;
        fn GetLastError() -> u32;
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn acquire_single_instance(background: bool) -> Option<isize> {
        let name = to_wide(WAKE_EVENT_NAME);
        let h = unsafe { CreateEventW(core::ptr::null_mut(), 0, 0, name.as_ptr()) };
        if h == 0 {
            return Some(0);
        }
        let err = unsafe { GetLastError() };
        if err == ERROR_ALREADY_EXISTS {
            if !background {
                unsafe { SetEvent(h); }
            }
            unsafe { CloseHandle(h); }
            return None;
        }
        Some(h)
    }

    pub fn wait_wake_event(handle: isize) -> bool {
        if handle == 0 {
            return false;
        }
        unsafe { WaitForSingleObject(handle, INFINITE) == 0 }
    }

    const RUN_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    const RUN_VALUE: &str = "AgentRulesManager";
    const PREF_KEY: &str = "Software\\DevCentr\\AgentRulesManager";
    const PREF_VALUE: &str = "StartWithWindows";

    fn read_pref() -> Option<u32> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        hkcu.open_subkey(PREF_KEY)
            .ok()
            .and_then(|k| k.get_value::<u32, _>(PREF_VALUE).ok())
    }

    fn write_pref(enabled: bool) -> Result<(), String> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let (key, _) = hkcu.create_subkey(PREF_KEY).map_err(|e| e.to_string())?;
        key.set_value(PREF_VALUE, &if enabled { 1u32 } else { 0u32 })
            .map_err(|e| e.to_string())
    }

    fn apply_run_key(enabled: bool) -> Result<(), String> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let (key, _) = hkcu.create_subkey(RUN_KEY).map_err(|e| e.to_string())?;
        if enabled {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            let val = format!("\"{}\" --background", exe.display());
            key.set_value(RUN_VALUE, &val).map_err(|e| e.to_string())?;
        } else {
            let _ = key.delete_value(RUN_VALUE);
        }
        Ok(())
    }

    pub fn autostart_status() -> bool {
        super::start_with_windows_from_pref(read_pref())
    }

    pub fn set_autostart(enabled: bool) -> Result<bool, String> {
        write_pref(enabled)?;
        apply_run_key(enabled)?;
        Ok(enabled)
    }
}

#[cfg(not(windows))]
mod win {
    pub fn acquire_single_instance(_background: bool) -> Option<isize> { Some(0) }
    pub fn wait_wake_event(_handle: isize) -> bool { false }
    pub fn autostart_status() -> bool { false }
    pub fn set_autostart(_enabled: bool) -> Result<bool, String> { Ok(false) }
}

pub fn acquire_single_instance(background: bool) -> Option<isize> {
    win::acquire_single_instance(background)
}

pub fn start_wake_listener(app: AppHandle, handle: isize) {
    if handle == 0 {
        return;
    }
    std::thread::spawn(move || {
        while win::wait_wake_event(handle) {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.set_skip_taskbar(false);
                let _ = w.show();
                let _ = w.unminimize();
                let _ = w.set_focus();
                let _ = app.emit("agent-rules://revealed", serde_json::json!({ "activated": true }));
            }
        }
    });
}

#[tauri::command]
pub fn autostart_status() -> bool {
    win::autostart_status()
}

#[tauri::command]
pub fn set_autostart(enabled: bool) -> Result<bool, String> {
    win::set_autostart(enabled)
}

#[tauri::command]
pub fn quit_app(app: AppHandle) {
    app.exit(0);
}

#[cfg(test)]
mod tests {
    use super::start_with_windows_from_pref;

    #[test]
    fn autostart_is_opt_in() {
        assert!(!start_with_windows_from_pref(None));
        assert!(!start_with_windows_from_pref(Some(0)));
        assert!(start_with_windows_from_pref(Some(1)));
    }
}
