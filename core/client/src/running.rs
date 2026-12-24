//! The host that runs on this computer, whichever release it is of: found by the port it has.

use std::{
    io::{self, ErrorKind},
    path::Path,
};

use crate::start::PROGRAM;

/// Ends the program that has the port, if it is a host. Another one is left alone.
pub fn stop(port: u16) -> io::Result<()> {
    let Some(process) = system::owner(port)? else {
        return Ok(());
    };
    let program = system::program(process)?;
    if !is_host(&program) {
        let said = format!("port {port} is used by {}, not by {PROGRAM}", program.display());
        return Err(io::Error::new(ErrorKind::AddrInUse, said));
    }
    system::end(process)
}

fn is_host(program: &Path) -> bool {
    program
        .file_name()
        .is_some_and(|name| name.eq_ignore_ascii_case(PROGRAM))
}

#[cfg(windows)]
mod system {
    use std::{ffi::OsString, io, os::windows::ffi::OsStringExt, path::PathBuf};

    use windows_sys::Win32::{
        Foundation::{CloseHandle, ERROR_INSUFFICIENT_BUFFER, HANDLE, NO_ERROR},
        NetworkManagement::IpHelper::{
            GetExtendedTcpTable, MIB_TCPROW_OWNER_PID, TCP_TABLE_OWNER_PID_LISTENER,
        },
        Networking::WinSock::AF_INET,
        System::Threading::{
            OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_TERMINATE, QueryFullProcessImageNameW,
            TerminateProcess,
        },
    };

    const NUMBER: usize = size_of::<u32>();
    const NUMBERS_PER_ROW: usize = size_of::<MIB_TCPROW_OWNER_PID>() / NUMBER;
    const LONGEST_PATH: usize = 32_768;

    struct Process(HANDLE);

    impl Process {
        fn open(id: u32, rights: u32) -> io::Result<Self> {
            // SAFETY: a plain call.
            let handle = unsafe { OpenProcess(rights, 0, id) };
            if handle.is_null() {
                return Err(io::Error::last_os_error());
            }
            Ok(Self(handle))
        }
    }

    impl Drop for Process {
        fn drop(&mut self) {
            // SAFETY: opened above, and closed only here.
            unsafe { CloseHandle(self.0) };
        }
    }

    /// The program that listens on the port.
    pub fn owner(port: u16) -> io::Result<Option<u32>> {
        let table = listeners()?;
        let (count, rows) = table.split_first().unwrap_or((&0, &[]));
        let (rows, _) = rows.as_chunks::<NUMBERS_PER_ROW>();
        let mut rows = rows.iter().take(*count as usize);
        // State, local address, local port as the network writes it, remote address and port, program.
        let found = rows.find(|row| u16::from_be(row[2] as u16) == port);
        Ok(found.map(|row| row[5]))
    }

    /// How many rows there are, then the rows. All of it is numbers of 32 bits.
    fn listeners() -> io::Result<Vec<u32>> {
        let mut table: Vec<u32> = Vec::new();
        loop {
            let mut size = (table.len() * NUMBER) as u32;
            // SAFETY: `size` is how much room there is in `table`.
            let result = unsafe {
                GetExtendedTcpTable(
                    table.as_mut_ptr().cast(),
                    &mut size,
                    0,
                    AF_INET.into(),
                    TCP_TABLE_OWNER_PID_LISTENER,
                    0,
                )
            };
            match result {
                NO_ERROR => return Ok(table),
                // More may have come since it was measured.
                ERROR_INSUFFICIENT_BUFFER => table.resize((size as usize).div_ceil(NUMBER), 0),
                error => return Err(io::Error::from_raw_os_error(error as i32)),
            }
        }
    }

    pub fn program(id: u32) -> io::Result<PathBuf> {
        let process = Process::open(id, PROCESS_QUERY_LIMITED_INFORMATION)?;
        let mut path = vec![0; LONGEST_PATH];
        let mut length = path.len() as u32;
        // SAFETY: `length` is how much room there is in `path`, and then how much was written.
        if unsafe { QueryFullProcessImageNameW(process.0, 0, path.as_mut_ptr(), &mut length) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(OsString::from_wide(&path[..length as usize]).into())
    }

    pub fn end(id: u32) -> io::Result<()> {
        let process = Process::open(id, PROCESS_TERMINATE)?;
        // SAFETY: a process that was opened to be ended.
        if unsafe { TerminateProcess(process.0, 0) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }
}

#[cfg(unix)]
mod system {
    use std::io;

    pub use found::{owner, program};

    pub fn end(id: u32) -> io::Result<()> {
        // SAFETY: a plain call.
        if unsafe { libc::kill(id as libc::pid_t, libc::SIGTERM) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    #[cfg(target_os = "linux")]
    mod found {
        use std::{fs, io, path::PathBuf};

        const LISTENS: &str = "0A";

        /// The program that listens on the port. One of another user is not found.
        pub fn owner(port: u16) -> io::Result<Option<u32>> {
            let table = fs::read_to_string("/proc/net/tcp")?;
            let end = format!(":{port:04X}");
            let sockets: Vec<PathBuf> = table
                .lines()
                .filter_map(|line| {
                    let parts: Vec<&str> = line.split_whitespace().collect();
                    let is_it = parts.get(1)?.ends_with(&end) && *parts.get(3)? == LISTENS;
                    is_it.then(|| parts.get(9).map(|inode| format!("socket:[{inode}]").into()))?
                })
                .collect();
            let has_it = |id: &u32| {
                let open = fs::read_dir(format!("/proc/{id}/fd"))
                    .into_iter()
                    .flatten()
                    .flatten();
                let mut open = open.filter_map(|file| fs::read_link(file.path()).ok());
                open.any(|file| sockets.contains(&file))
            };
            let mut programs = fs::read_dir("/proc")?
                .flatten()
                .filter_map(|folder| folder.file_name().to_str()?.parse().ok());
            Ok(programs.find(has_it))
        }

        /// By its name only: the file may be another one since an update.
        pub fn program(id: u32) -> io::Result<PathBuf> {
            Ok(fs::read_to_string(format!("/proc/{id}/comm"))?.trim_end().into())
        }
    }

    #[cfg(not(target_os = "linux"))]
    mod found {
        use std::{io, path::PathBuf, process::Command};

        fn said(program: &str, args: &[&str]) -> io::Result<String> {
            let output = Command::new(program).args(args).output()?;
            Ok(String::from_utf8_lossy(&output.stdout).trim().to_owned())
        }

        /// The program that listens on the port.
        pub fn owner(port: u16) -> io::Result<Option<u32>> {
            let of_port = format!("-iTCP:{port}");
            let found = said("/usr/sbin/lsof", &["-nP", "-t", &of_port, "-sTCP:LISTEN"])?;
            Ok(found.lines().next().and_then(|id| id.parse().ok()))
        }

        pub fn program(id: u32) -> io::Result<PathBuf> {
            Ok(said("/bin/ps", &["-o", "comm=", "-p", &id.to_string()])?.into())
        }
    }
}

#[cfg(test)]
mod tests {
    use std::net::{Ipv4Addr, TcpListener};

    use super::*;

    #[test]
    fn another_program_that_has_the_port_is_left_alone() {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        assert_eq!(system::owner(port).unwrap(), Some(std::process::id()));
        // This test itself would be ended otherwise.
        let refused = stop(port).unwrap_err();
        assert_eq!(refused.kind(), ErrorKind::AddrInUse, "{refused}");
        drop(listener);
        assert_eq!(system::owner(port).unwrap(), None);
    }

    #[test]
    fn a_host_is_known_by_its_name() {
        assert!(is_host(&Path::new("some/folder").join(PROGRAM)));
        assert!(!is_host(Path::new("some/agenttermd/other")));
    }
}
