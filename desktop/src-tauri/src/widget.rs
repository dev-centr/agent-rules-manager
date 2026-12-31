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

    #[link(name = "user32")]
    extern "system" {
        fn AllowSetForegroundWindow(dwProcessId: u32) -> i32;
    }

    const ASFW_ANY: u32 = 0xFFFF_FFFF;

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
                unsafe {
                    AllowSetForegroundWindow(ASFW_ANY);
                    SetEvent(h);
                }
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
                if w.is_minimized().unwrap_or(false) {
                    let _ = w.unminimize();
                }
                let _ = w.set_focus();
                #[cfg(windows)]
                if let Ok(hwnd) = w.hwnd() {
                    bring_to_foreground_and_pulse(hwnd.0 as isize, 0xCC7040);
                }
                let _ = app.emit("agent-rules://revealed", serde_json::json!({ "activated": true, "pulse": true }));
            }
        }
    });
}

#[cfg(windows)]
fn bring_to_foreground_and_pulse(hwnd: isize, accent_rgb: u32) {
    use std::ffi::c_void;
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use std::time::{Duration, Instant};

    const SW_SHOW: i32 = 5;
    const SW_RESTORE: i32 = 9;
    const SWP_NOSIZE: u32 = 0x0001;
    const SWP_NOMOVE: u32 = 0x0002;
    const SWP_NOZORDER: u32 = 0x0004;
    const SWP_NOACTIVATE: u32 = 0x0010;
    const SWP_SHOWWINDOW: u32 = 0x0040;
    const HWND_TOP: isize = 0;
    const HWND_TOPMOST: isize = -1;
    const HWND_NOTOPMOST: isize = -2;
    const MONITOR_DEFAULTTONULL: u32 = 0;
    const SPI_GETWORKAREA: u32 = 0x0030;
    const SPI_GETCLIENTAREAANIMATION: u32 = 0x1042;
    const DWMWA_EXTENDED_FRAME_BOUNDS: u32 = 9;
    const DWMWA_BORDER_COLOR: u32 = 34;
    const DWMWA_COLOR_DEFAULT: u32 = 0xFFFF_FFFF;
    const WS_EX_LAYERED: u32 = 0x0008_0000;
    const WS_EX_TRANSPARENT: u32 = 0x0000_0020;
    const WS_EX_TOOLWINDOW: u32 = 0x0000_0080;
    const WS_EX_NOACTIVATE: u32 = 0x0800_0000;
    const WS_POPUP: u32 = 0x8000_0000;
    const ULW_ALPHA: u32 = 0x0000_0002;

    static PULSE_GEN: AtomicU64 = AtomicU64::new(0);
    static HALO_REG: AtomicBool = AtomicBool::new(false);

    #[repr(C)] #[derive(Clone, Copy, Default)] struct Rect { left: i32, top: i32, right: i32, bottom: i32 }
    #[repr(C)] struct Point { x: i32, y: i32 }
    #[repr(C)] struct Size { cx: i32, cy: i32 }
    #[repr(C)] struct BlendFn { op: u8, flags: u8, alpha: u8, fmt: u8 }
    #[repr(C)] struct BmiH { s: u32, w: i32, h: i32, p: u16, b: u16, c: u32, i: u32, x: i32, y: i32, u: u32, m: u32 }
    #[repr(C)] struct Bmi { h: BmiH, col: [u32; 1] }
    #[repr(C)] struct Wc { cb: u32, st: u32, wp: Option<unsafe extern "system" fn(isize, u32, usize, isize) -> isize>, ce: i32, we: i32, hi: isize, ic: isize, cu: isize, br: isize, mn: *const u16, cn: *const u16, sm: isize }

    #[link(name = "user32")]
    extern "system" {
        fn AttachThreadInput(a: u32, b: u32, f: i32) -> i32;
        fn BringWindowToTop(h: isize) -> i32;
        fn CreateWindowExW(ex: u32, c: *const u16, t: *const u16, s: u32, x: i32, y: i32, w: i32, h: i32, p: isize, m: isize, i: isize, lp: *mut c_void) -> isize;
        fn DefWindowProcW(h: isize, m: u32, w: usize, l: isize) -> isize;
        fn DestroyWindow(h: isize) -> i32;
        fn GetDpiForWindow(h: isize) -> u32;
        fn GetForegroundWindow() -> isize;
        fn GetWindowRect(h: isize, r: *mut Rect) -> i32;
        fn GetWindowThreadProcessId(h: isize, p: *mut u32) -> u32;
        fn IsIconic(h: isize) -> i32;
        fn IsWindow(h: isize) -> i32;
        fn IsWindowVisible(h: isize) -> i32;
        fn IsZoomed(h: isize) -> i32;
        fn MonitorFromWindow(h: isize, f: u32) -> isize;
        fn RegisterClassExW(wc: *const Wc) -> u16;
        fn SetActiveWindow(h: isize) -> isize;
        fn SetForegroundWindow(h: isize) -> i32;
        fn SetWindowPos(h: isize, a: isize, x: i32, y: i32, cx: i32, cy: i32, f: u32) -> i32;
        fn ShowWindow(h: isize, c: i32) -> i32;
        fn SystemParametersInfoW(a: u32, p: u32, pv: *mut c_void, ini: u32) -> i32;
        fn UpdateLayeredWindow(h: isize, hd: isize, pd: *const Point, ps: *const Size, hs: isize, pss: *const Point, cr: u32, pb: *const BlendFn, fl: u32) -> i32;
    }
    #[link(name = "kernel32")] extern "system" { fn GetCurrentThreadId() -> u32; fn GetModuleHandleW(n: *const u16) -> isize; }
    #[link(name = "gdi32")] extern "system" { fn CreateCompatibleDC(h: isize) -> isize; fn CreateDIBSection(h: isize, b: *const Bmi, u: u32, p: *mut *mut c_void, s: isize, o: u32) -> isize; fn DeleteDC(h: isize) -> i32; fn DeleteObject(o: isize) -> i32; fn SelectObject(h: isize, o: isize) -> isize; }
    #[link(name = "dwmapi")] extern "system" { fn DwmGetWindowAttribute(h: isize, a: u32, pv: *mut c_void, cb: u32) -> i32; fn DwmSetWindowAttribute(h: isize, a: u32, pv: *const c_void, cb: u32) -> i32; }

    fn lerp(a: u32, b: u32, t: f32) -> u32 {
        let u = t.clamp(0.0, 1.0); let v = 1.0 - u;
        let r = (((a >> 16) & 0xFF) as f32 * v + ((b >> 16) & 0xFF) as f32 * u + 0.5) as u32;
        let g = (((a >> 8) & 0xFF) as f32 * v + ((b >> 8) & 0xFF) as f32 * u + 0.5) as u32;
        let bl = ((a & 0xFF) as f32 * v + (b & 0xFF) as f32 * u + 0.5) as u32;
        (r << 16) | (g << 8) | bl
    }
    fn bgr(rgb: u32) -> u32 { ((rgb >> 16) & 0xFF) | (rgb & 0x00FF00) | ((rgb & 0xFF) << 16) }
    fn env(t: f32) -> f32 {
        if !(t > 0.0) || !(t < 1.0) { 0.0 }
        else { ((std::f32::consts::PI * t).sin() * (0.85 - 0.15 * (2.0 * std::f32::consts::PI * t).cos())).clamp(0.0, 1.0) }
    }
    fn vrect(h: isize) -> Rect {
        let mut r = Rect::default();
        if unsafe { DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, &mut r as *mut _ as *mut c_void, 16) } != 0 {
            unsafe { GetWindowRect(h, &mut r); }
        }
        r
    }

    if hwnd == 0 || unsafe { IsWindow(hwnd) == 0 } { return; }
    unsafe {
        if IsIconic(hwnd) != 0 { ShowWindow(hwnd, SW_RESTORE); }
        else if IsWindowVisible(hwnd) == 0 { ShowWindow(hwnd, SW_SHOW); }
        if MonitorFromWindow(hwnd, MONITOR_DEFAULTTONULL) == 0 {
            let mut wa = Rect::default();
            if SystemParametersInfoW(SPI_GETWORKAREA, 0, &mut wa as *mut _ as *mut c_void, 0) != 0 {
                SetWindowPos(hwnd, 0, wa.left + 40, wa.top + 40, 0, 0, SWP_NOSIZE | SWP_NOZORDER);
            }
        }
        BringWindowToTop(hwnd); SetForegroundWindow(hwnd);
        if GetForegroundWindow() != hwnd {
            let fg = GetForegroundWindow();
            let fg_tid = if fg != 0 { GetWindowThreadProcessId(fg, core::ptr::null_mut()) } else { 0 };
            let my_tid = GetCurrentThreadId();
            let attached = fg_tid != 0 && fg_tid != my_tid && AttachThreadInput(my_tid, fg_tid, 1) != 0;
            SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
            SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
            BringWindowToTop(hwnd); SetForegroundWindow(hwnd); SetActiveWindow(hwnd);
            if attached { AttachThreadInput(my_tid, fg_tid, 0); }
        }
    }
    let gen = PULSE_GEN.fetch_add(1, Ordering::SeqCst) + 1;
    let mut anim: i32 = 1;
    unsafe { SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &mut anim as *mut _ as *mut c_void, 0); }
    let reduced = anim == 0;
    let eff_ms = if reduced { 380u32 } else { 750u32 };
    let bright = lerp(accent_rgb, 0xFFFFFF, 0.25);

    std::thread::spawn(move || unsafe {
        if IsWindow(hwnd) == 0 || IsWindowVisible(hwnd) == 0 { return; }
        let maxd = IsZoomed(hwnd) != 0;
        let vis = vrect(hwnd);
        let dscale = GetDpiForWindow(hwnd).max(96) as f32 / 96.0;
        let pad = (14.0 * dscale + 0.5).max(8.0) as i32;
        let cr = if maxd { 0.0 } else { (8.0 * dscale).max(4.0) };
        let (wx, wy) = if maxd { (vis.left, vis.top) } else { (vis.left - pad, vis.top - pad) };
        let (ww, wh) = if maxd { ((vis.right - vis.left).max(1), (vis.bottom - vis.top).max(1)) } else { ((vis.right - vis.left + pad * 2).max(1), (vis.bottom - vis.top + pad * 2).max(1)) };
        let cls: Vec<u16> = "ArmPulseHaloWnd\0".encode_utf16().collect();
        if !HALO_REG.swap(true, Ordering::SeqCst) {
            let wc = Wc { cb: std::mem::size_of::<Wc>() as u32, st: 0, wp: Some(DefWindowProcW), ce: 0, we: 0, hi: GetModuleHandleW(core::ptr::null()), ic: 0, cu: 0, br: 0, mn: core::ptr::null(), cn: cls.as_ptr(), sm: 0 };
            RegisterClassExW(&wc);
        }
        let empty = [0u16];
        let halo = CreateWindowExW(WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, cls.as_ptr(), empty.as_ptr(), WS_POPUP, wx, wy, ww, wh, 0, 0, GetModuleHandleW(core::ptr::null()), core::ptr::null_mut());
        let (dc, dib, old, bits) = if halo != 0 {
            let dc = CreateCompatibleDC(0);
            let bmi = Bmi { h: BmiH { s: 40, w: ww, h: -wh, p: 1, b: 32, c: 0, i: 0, x: 0, y: 0, u: 0, m: 0 }, col: [0] };
            let mut p: *mut c_void = core::ptr::null_mut();
            let dib = CreateDIBSection(dc, &bmi, 0, &mut p, 0, 0);
            let old = if dib != 0 { SelectObject(dc, dib) } else { 0 };
            SetWindowPos(halo, HWND_TOP, wx, wy, ww, wh, SWP_NOACTIVATE | SWP_SHOWWINDOW);
            (dc, dib, old, p as *mut u32)
        } else { (0, 0, 0, core::ptr::null_mut()) };
        let start = Instant::now();
        while PULSE_GEN.load(Ordering::SeqCst) == gen {
            if IsWindow(hwnd) == 0 || IsWindowVisible(hwnd) == 0 { break; }
            let prog = start.elapsed().as_secs_f32() * 1000.0 / eff_ms as f32;
            if prog >= 1.0 { break; }
            let inten = if reduced { 0.72 } else { env(prog) };
            let bval = bgr(lerp(accent_rgb, bright, inten));
            DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &bval as *const _ as *const c_void, 4);
            if halo != 0 && !bits.is_null() {
                let cur = vrect(hwnd); let cm = IsZoomed(hwnd) != 0;
                let (cx, cy) = (ww as f32 * 0.5, wh as f32 * 0.5);
                let (hw, hh) = if cm { (cx, cy) } else { ((cx - pad as f32).max(1.0), (cy - pad as f32).max(1.0)) };
                let rim = (pad as f32 * 0.14).max(1.25); let fall = (pad as f32).max(4.0);
                let (gr, gg, gb) = (((bright >> 16) & 0xFF) as f32 / 255.0, ((bright >> 8) & 0xFF) as f32 / 255.0, (bright & 0xFF) as f32 / 255.0);
                for y in 0..wh {
                    let row = bits.add((y as usize) * (ww as usize)); let py = y as f32 + 0.5;
                    for x in 0..ww {
                        let dx = (x as f32 + 0.5 - cx).abs() - (hw - cr); let dy = (py - cy).abs() - (hh - cr);
                        let sd = (dx.max(0.0).powi(2) + dy.max(0.0).powi(2)).sqrt() + dx.max(dy).min(0.0) - cr;
                        let a = if !cm {
                            if sd >= -rim && sd <= fall {
                                if sd < 0.0 { let e = 1.0 - (-sd / rim); 0.72 * e * e }
                                else if sd <= rim { 0.88 }
                                else { let u = (1.0 - (sd - rim) / (fall - rim)).clamp(0.0, 1.0); 0.68 * u * u * u }
                            } else { 0.0 }
                        } else if sd <= 0.0 && sd >= -fall {
                            let d = -sd; if d <= rim * 1.4 { 0.88 } else { let u = (1.0 - (d - rim * 1.4) / (fall - rim * 1.4)).clamp(0.0, 1.0); 0.62 * u * u * u }
                        } else { 0.0 };
                        let ab = ((a * inten).clamp(0.0, 1.0) * 255.0 + 0.5) as u8;
                        *row.add(x as usize) = if ab == 0 { 0 } else { ((ab as u32) << 24) | (((gr * ab as f32 + 0.5) as u32) << 16) | (((gg * ab as f32 + 0.5) as u32) << 8) | ((gb * ab as f32 + 0.5) as u32) };
                    }
                }
                let bf = BlendFn { op: 0, flags: 0, alpha: 255, fmt: 1 };
                UpdateLayeredWindow(halo, 0, &Point { x: if cm { cur.left } else { cur.left - pad }, y: if cm { cur.top } else { cur.top - pad } }, &Size { cx: ww, cy: wh }, dc, &Point { x: 0, y: 0 }, 0, &bf, ULW_ALPHA);
                SetWindowPos(halo, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
            }
            std::thread::sleep(Duration::from_millis(16));
        }
        if PULSE_GEN.load(Ordering::SeqCst) == gen {
            let def = DWMWA_COLOR_DEFAULT;
            DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &def as *const _ as *const c_void, 4);
        }
        if halo != 0 { DestroyWindow(halo); }
        if dib != 0 { SelectObject(dc, old); DeleteObject(dib); }
        if dc != 0 { DeleteDC(dc); }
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
