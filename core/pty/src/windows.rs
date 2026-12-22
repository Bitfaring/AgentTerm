//! ConPTY. The one beside this program is used (Windows Terminal's own, which is newer and the
//! same on every Windows), or Windows' where it is missing.

use std::{
    collections::BTreeMap,
    env,
    ffi::{OsStr, OsString, c_void},
    fs::File,
    io::{self, Read, Write},
    mem,
    os::windows::{
        ffi::OsStrExt,
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    ptr,
    sync::{Arc, Mutex, OnceLock},
    thread::{self, JoinHandle},
    time::Duration,
};

use windows_sys::{
    Win32::{
        Foundation::{HANDLE, WAIT_OBJECT_0},
        System::{
            Console::{COORD, ClosePseudoConsole, CreatePseudoConsole, HPCON, ResizePseudoConsole},
            LibraryLoader::{
                GetProcAddress, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR, LOAD_LIBRARY_SEARCH_SYSTEM32,
                LoadLibraryExW,
            },
            Pipes::CreatePipe,
            Threading::{
                CREATE_UNICODE_ENVIRONMENT, CreateProcessW, DeleteProcThreadAttributeList,
                EXTENDED_STARTUPINFO_PRESENT, GetExitCodeProcess, INFINITE,
                InitializeProcThreadAttributeList, LPPROC_THREAD_ATTRIBUTE_LIST,
                PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, PROCESS_INFORMATION, STARTF_USESTDHANDLES,
                STARTUPINFOEXW, TerminateProcess, UpdateProcThreadAttribute, WaitForSingleObject,
            },
        },
    },
    core::HRESULT,
};

use crate::{Launch, Started};

/// How long a program may take to end once its terminal is gone, before it is ended for it.
const HANG_UP_GRACE: Duration = Duration::from_secs(3);

type Create = unsafe extern "system" fn(COORD, HANDLE, HANDLE, u32, *mut HPCON) -> HRESULT;
type Resize = unsafe extern "system" fn(HPCON, COORD) -> HRESULT;
type Close = unsafe extern "system" fn(HPCON);

struct ConPty {
    create: Create,
    resize: Resize,
    close: Close,
}

fn conpty() -> &'static ConPty {
    static LOADED: OnceLock<ConPty> = OnceLock::new();
    LOADED.get_or_init(|| {
        bundled().unwrap_or(ConPty {
            create: CreatePseudoConsole,
            resize: ResizePseudoConsole,
            close: ClosePseudoConsole,
        })
    })
}

fn bundled() -> Option<ConPty> {
    let beside = env::current_exe().ok()?;
    // Tests run from a folder further down than the libraries. A release looks beside itself only.
    let depth = if cfg!(debug_assertions) { usize::MAX } else { 1 };
    let library = beside
        .ancestors()
        .skip(1)
        .take(depth)
        .map(|folder| folder.join("conpty.dll"))
        .find(|file| file.exists())?;
    if !library.with_file_name("OpenConsole.exe").exists() {
        return None;
    }
    let path = wide(library.as_os_str());
    // SAFETY: a full path, so nothing else is found under the name; the functions have the
    // signatures of the package's conpty.h; the library is never unloaded.
    unsafe {
        let flags = LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32;
        let module = LoadLibraryExW(path.as_ptr(), ptr::null_mut(), flags);
        if module.is_null() {
            return None;
        }
        Some(ConPty {
            create: mem::transmute::<unsafe extern "system" fn() -> isize, Create>(GetProcAddress(
                module,
                c"ConptyCreatePseudoConsole".as_ptr().cast(),
            )?),
            resize: mem::transmute::<unsafe extern "system" fn() -> isize, Resize>(GetProcAddress(
                module,
                c"ConptyResizePseudoConsole".as_ptr().cast(),
            )?),
            close: mem::transmute::<unsafe extern "system" fn() -> isize, Close>(GetProcAddress(
                module,
                c"ConptyClosePseudoConsole".as_ptr().cast(),
            )?),
        })
    }
}

struct Shared {
    /// `None` once closed. Behind a lock, so that a resize never meets a closed one.
    console: Mutex<Option<HPCON>>,
    process: OwnedHandle,
}

impl Shared {
    fn close_console(&self) {
        let console = self.console.lock().unwrap().take();
        if let Some(console) = console {
            // SAFETY: taken from its place, so it is closed once.
            unsafe { (conpty().close)(console) }
        }
    }
}

impl Drop for Shared {
    fn drop(&mut self) {
        self.close_console();
    }
}

#[derive(Clone)]
pub struct Process(Arc<Shared>);

impl Process {
    pub fn resize(&self, cols: u16, rows: u16) -> io::Result<()> {
        match *self.0.console.lock().unwrap() {
            // SAFETY: open, as the lock is held.
            Some(console) => succeeded(unsafe { (conpty().resize)(console, coord(cols, rows)) }),
            None => Ok(()),
        }
    }

    /// Waits for the program to end and gives its exit code. Its output ends after this.
    pub fn wait(&self) -> io::Result<i32> {
        let process = self.0.process.as_raw_handle();
        let mut code = 0;
        // SAFETY: the handle is owned by `self`.
        unsafe {
            if WaitForSingleObject(process, INFINITE) != WAIT_OBJECT_0
                || GetExitCodeProcess(process, &mut code) == 0
            {
                return Err(io::Error::last_os_error());
            }
        }
        // What it wrote last is drawn before its output ends.
        self.0.close_console();
        Ok(code as i32)
    }

    /// Takes the terminal away, which tells every program on it to end, as closing a window does.
    /// Programs with a window of their own, started from the shell, are left alone.
    /// The thread it returns ends when the program has.
    pub fn hang_up(&self) -> JoinHandle<()> {
        let shared = Arc::clone(&self.0);
        thread::spawn(move || {
            shared.close_console();
            let process = shared.process.as_raw_handle();
            // SAFETY: the handle is owned by `shared`.
            unsafe {
                if WaitForSingleObject(process, HANG_UP_GRACE.as_millis() as u32) != WAIT_OBJECT_0 {
                    TerminateProcess(process, 1);
                }
            }
        })
    }
}

pub struct Input(File);
pub struct Output(File);

impl Write for Input {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.write(bytes)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Read for Output {
    /// 0 once the terminal is gone.
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        match self.0.read(buffer) {
            Err(error) if error.kind() == io::ErrorKind::BrokenPipe => Ok(0),
            result => result,
        }
    }
}

pub fn start(launch: &Launch) -> io::Result<Started> {
    let (input_read, input_write) = pipe()?;
    let (output_read, output_write) = pipe()?;
    let mut console: HPCON = 0;
    // SAFETY: both pipe ends are open during the call, which makes copies of them.
    succeeded(unsafe {
        (conpty().create)(
            coord(launch.cols, launch.rows),
            input_read.as_raw_handle(),
            output_write.as_raw_handle(),
            0,
            &mut console,
        )
    })?;
    drop((input_read, output_write));
    let process = spawn(launch, console).inspect_err(|_| {
        // SAFETY: nothing else has it.
        unsafe { (conpty().close)(console) }
    })?;
    let shared = Shared {
        console: Mutex::new(Some(console)),
        process,
    };
    Ok(Started {
        process: Process(Arc::new(shared)),
        input: Input(input_write.into()),
        output: Output(output_read.into()),
    })
}

fn spawn(launch: &Launch, console: HPCON) -> io::Result<OwnedHandle> {
    let mut size = 0;
    // SAFETY: asks for the size only.
    unsafe { InitializeProcThreadAttributeList(ptr::null_mut(), 1, 0, &mut size) };
    // Of words, for its alignment.
    let mut storage = vec![0usize; size.div_ceil(size_of::<usize>())];
    let attributes: LPPROC_THREAD_ATTRIBUTE_LIST = storage.as_mut_ptr().cast();
    let mut command = command_line(launch);
    let environment = environment(launch);
    let cwd = wide(launch.cwd.as_os_str());
    // SAFETY: every pointer is to something that lives past the calls; the handles of the new
    // process are owned from here on.
    unsafe {
        if InitializeProcThreadAttributeList(attributes, 1, 0, &mut size) == 0 {
            return Err(io::Error::last_os_error());
        }
        let mut startup: STARTUPINFOEXW = mem::zeroed();
        startup.StartupInfo.cb = size_of::<STARTUPINFOEXW>() as u32;
        // With none given: this process's own, when it has any, would be used in the console's place.
        startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
        startup.lpAttributeList = attributes;
        let mut started: PROCESS_INFORMATION = mem::zeroed();
        let made = UpdateProcThreadAttribute(
            attributes,
            0,
            PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE as usize,
            console as *const c_void,
            size_of::<HPCON>(),
            ptr::null_mut(),
            ptr::null(),
        ) != 0
            && CreateProcessW(
                ptr::null(),
                command.as_mut_ptr(),
                ptr::null(),
                ptr::null(),
                0,
                EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                environment.as_ptr().cast(),
                cwd.as_ptr(),
                &startup.StartupInfo,
                &mut started,
            ) != 0;
        let error = io::Error::last_os_error();
        DeleteProcThreadAttributeList(attributes);
        if !made {
            return Err(error);
        }
        drop(OwnedHandle::from_raw_handle(started.hThread));
        Ok(OwnedHandle::from_raw_handle(started.hProcess))
    }
}

fn pipe() -> io::Result<(OwnedHandle, OwnedHandle)> {
    let (mut read, mut write) = (ptr::null_mut(), ptr::null_mut());
    // SAFETY: both are open once the call succeeded, and owned from here on.
    unsafe {
        if CreatePipe(&mut read, &mut write, ptr::null(), 0) == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok((
            OwnedHandle::from_raw_handle(read),
            OwnedHandle::from_raw_handle(write),
        ))
    }
}

/// This process's environment with the launch's changes, sorted as Windows wants it.
fn environment(launch: &Launch) -> Vec<u16> {
    let key = |name: &OsStr| name.to_string_lossy().to_uppercase();
    let mut variables: BTreeMap<String, (OsString, OsString)> = env::vars_os()
        .map(|(name, value)| (key(&name), (name, value)))
        .collect();
    for (name, value) in &launch.env {
        match value {
            Some(value) => variables.insert(key(name), (name.clone(), value.clone())),
            None => variables.remove(&key(name)),
        };
    }
    let mut block = Vec::new();
    for (name, value) in variables.values() {
        block.extend(name.encode_wide());
        block.push(u16::from(b'='));
        block.extend(value.encode_wide());
        block.push(0);
    }
    block.push(0);
    block
}

fn command_line(launch: &Launch) -> Vec<u16> {
    let mut line = Vec::new();
    append_quoted(&mut line, launch.program.as_os_str());
    for arg in &launch.args {
        line.push(u16::from(b' '));
        append_quoted(&mut line, arg);
    }
    line.push(0);
    line
}

/// As `CommandLineToArgvW` and the C runtime take a command line apart: backslashes count only
/// before a quote.
fn append_quoted(line: &mut Vec<u16>, arg: &OsStr) {
    const QUOTE: u16 = b'"' as u16;
    const BACKSLASH: u16 = b'\\' as u16;
    let arg: Vec<u16> = arg.encode_wide().collect();
    let special = b" \t\n\"".map(u16::from);
    if !arg.is_empty() && !arg.iter().any(|unit| special.contains(unit)) {
        line.extend(arg);
        return;
    }
    line.push(QUOTE);
    let mut backslashes = 0;
    for unit in arg {
        if unit == QUOTE {
            line.extend(std::iter::repeat_n(BACKSLASH, backslashes + 1));
        }
        backslashes = if unit == BACKSLASH { backslashes + 1 } else { 0 };
        line.push(unit);
    }
    line.extend(std::iter::repeat_n(BACKSLASH, backslashes));
    line.push(QUOTE);
}

fn wide(text: &OsStr) -> Vec<u16> {
    text.encode_wide().chain([0]).collect()
}

fn coord(cols: u16, rows: u16) -> COORD {
    let within = |cells: u16| cells.clamp(1, i16::MAX as u16) as i16;
    COORD {
        X: within(cols),
        Y: within(rows),
    }
}

fn succeeded(result: HRESULT) -> io::Result<()> {
    if result >= 0 {
        Ok(())
    } else {
        Err(io::Error::from_raw_os_error(result))
    }
}

#[cfg(test)]
mod tests {
    use std::os::windows::ffi::OsStringExt;

    use super::*;

    #[test]
    fn the_bundled_console_is_found() {
        assert!(bundled().is_some());
    }

    #[test]
    fn arguments_are_quoted_as_windows_reads_them() {
        let quoted = |arg: &str| {
            let mut line = Vec::new();
            append_quoted(&mut line, OsStr::new(arg));
            OsString::from_wide(&line).into_string().unwrap()
        };
        assert_eq!(quoted("plain\\path"), "plain\\path");
        assert_eq!(quoted(""), "\"\"");
        assert_eq!(quoted("C:\\Program Files\\"), "\"C:\\Program Files\\\\\"");
        assert_eq!(quoted("say \"hi\""), "\"say \\\"hi\\\"\"");
        assert_eq!(quoted("a\\\"b"), "\"a\\\\\\\"b\"");
    }
}
