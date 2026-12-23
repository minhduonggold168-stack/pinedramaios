use std::ffi::c_void;
use std::sync::OnceLock;

pub const BELOW_NORMAL_PRIORITY_CLASS: u32 = 0x0000_4000;
pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;
pub const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: u32 = 0x0000_2000;
pub const JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS: u32 = 9;

#[cfg(windows)]
mod win32 {
    use super::*;

    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    pub struct IoCounters {
        pub read_operation_count: u64,
        pub write_operation_count: u64,
        pub other_operation_count: u64,
        pub read_transfer_count: u64,
        pub write_transfer_count: u64,
        pub other_transfer_count: u64,
    }

    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    pub struct JobObjectBasicLimitInformation {
        pub per_process_user_time_limit: i64,
        pub per_job_user_time_limit: i64,
        pub limit_flags: u32,
        pub minimum_working_set_size: usize,
        pub maximum_working_set_size: usize,
        pub active_process_limit: u32,
        pub affinity: usize,
        pub priority_class: u32,
        pub scheduling_class: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    pub struct JobObjectExtendedLimitInformation {
        pub basic_limit_information: JobObjectBasicLimitInformation,
        pub io_info: IoCounters,
        pub process_memory_limit: usize,
        pub job_memory_limit: usize,
        pub peak_process_memory_used: usize,
        pub peak_job_memory_used: usize,
    }

    #[link(name = "kernel32")]
    extern "system" {
        pub fn CreateJobObjectW(lp_job_attributes: *mut c_void, lp_name: *const u16)
            -> *mut c_void;
        pub fn SetInformationJobObject(
            h_job: *mut c_void,
            job_object_information_class: u32,
            lp_job_object_information: *const c_void,
            cb_job_object_information_length: u32,
        ) -> i32;
        pub fn AssignProcessToJobObject(h_job: *mut c_void, h_process: *mut c_void) -> i32;
        pub fn CloseHandle(h_object: *mut c_void) -> i32;
    }
}

/// RAII wrapper around a Windows Job Object configured with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`.
/// When dropped (or when PinePlay exits), Windows terminates every assigned child process.
pub struct ProcessJobGuard {
    handle: usize,
}

unsafe impl Send for ProcessJobGuard {}
unsafe impl Sync for ProcessJobGuard {}

impl ProcessJobGuard {
    #[cfg(windows)]
    pub fn new_scoped() -> Option<Self> {
        unsafe {
            let handle = win32::CreateJobObjectW(std::ptr::null_mut(), std::ptr::null());
            if handle.is_null() {
                return None;
            }
            let mut info = win32::JobObjectExtendedLimitInformation::default();
            info.basic_limit_information.limit_flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            let ok = win32::SetInformationJobObject(
                handle,
                JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS,
                &info as *const _ as *const c_void,
                std::mem::size_of::<win32::JobObjectExtendedLimitInformation>() as u32,
            );
            if ok == 0 {
                win32::CloseHandle(handle);
                return None;
            }
            Some(Self {
                handle: handle as usize,
            })
        }
    }

    #[cfg(not(windows))]
    pub fn new_scoped() -> Option<Self> {
        Some(Self { handle: 0 })
    }

    pub fn global() -> &'static ProcessJobGuard {
        static GLOBAL: OnceLock<ProcessJobGuard> = OnceLock::new();
        GLOBAL.get_or_init(|| Self::new_scoped().unwrap_or(Self { handle: 0 }))
    }

    pub fn is_valid(&self) -> bool {
        #[cfg(windows)]
        {
            self.handle != 0
        }
        #[cfg(not(windows))]
        {
            true
        }
    }

    #[cfg(windows)]
    pub fn assign_raw_handle(&self, proc_handle: *mut c_void) -> bool {
        if self.handle == 0 || proc_handle.is_null() {
            return false;
        }
        unsafe { win32::AssignProcessToJobObject(self.handle as *mut c_void, proc_handle) != 0 }
    }

    #[cfg(not(windows))]
    pub fn assign_raw_handle(&self, _proc_handle: *mut c_void) -> bool {
        true
    }

    pub fn assign_tokio_child(&self, child: &tokio::process::Child) -> bool {
        #[cfg(windows)]
        {
            if let Some(h) = child.raw_handle() {
                return self.assign_raw_handle(h as *mut c_void);
            }
            false
        }
        #[cfg(not(windows))]
        {
            let _ = child;
            true
        }
    }

    pub fn assign_std_child(&self, child: &std::process::Child) -> bool {
        #[cfg(windows)]
        {
            use std::os::windows::io::AsRawHandle;
            self.assign_raw_handle(child.as_raw_handle() as *mut c_void)
        }
        #[cfg(not(windows))]
        {
            let _ = child;
            true
        }
    }
}

impl Drop for ProcessJobGuard {
    fn drop(&mut self) {
        #[cfg(windows)]
        if self.handle != 0 {
            unsafe {
                win32::CloseHandle(self.handle as *mut c_void);
            }
            self.handle = 0;
        }
    }
}

/// Applies `CREATE_NO_WINDOW` and optionally `BELOW_NORMAL_PRIORITY_CLASS` on Windows
/// so background ffmpeg/python/sculta work never stalls the mouse or sibling Rust apps.
pub fn configure_background_tokio_command(cmd: &mut tokio::process::Command, below_normal: bool) {
    #[cfg(windows)]
    {
        let mut flags = CREATE_NO_WINDOW;
        if below_normal {
            flags |= BELOW_NORMAL_PRIORITY_CLASS;
        }
        cmd.creation_flags(flags);
    }
    #[cfg(not(windows))]
    {
        let _ = (cmd, below_normal);
    }
}

pub fn assign_tokio_child_to_global_job(child: &tokio::process::Child) -> bool {
    ProcessJobGuard::global().assign_tokio_child(child)
}

#[cfg(windows)]
pub fn extended_limit_info_size() -> usize {
    std::mem::size_of::<win32::JobObjectExtendedLimitInformation>()
}
