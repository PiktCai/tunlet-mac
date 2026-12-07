// Minimal zero-dependency Linux AF_VSOCK -> TCP loopback bridge for Tunlet MicroVM.
// Usage: vsock-bridge <vsock_port>:<target_host>:<target_port> [...]

use std::env;
use std::fs::File;
use std::io;
use std::net::{Shutdown, TcpStream};
use std::os::unix::io::{AsRawFd, FromRawFd, RawFd};
use std::process;
use std::thread;

#[derive(Debug, Clone, PartialEq, Eq)]
struct ForwardRule {
    vsock_port: u32,
    target_addr: String,
}

fn parse_forward_spec(spec: &str) -> Result<ForwardRule, String> {
    let mut parts = spec.splitn(3, ':');
    let vsock_part = parts
        .next()
        .ok_or_else(|| format!("invalid forward spec '{}'", spec))?;
    let host_part = parts
        .next()
        .ok_or_else(|| format!("invalid forward spec '{}'", spec))?;
    let port_part = parts
        .next()
        .ok_or_else(|| format!("invalid forward spec '{}'", spec))?;

    let vsock_port: u32 = vsock_part
        .parse()
        .map_err(|_| format!("invalid vsock port in '{}'", spec))?;
    if vsock_port == 0 {
        return Err(format!("vsock port must be non-zero in '{}'", spec));
    }
    if host_part.is_empty() {
        return Err(format!("empty target host in '{}'", spec));
    }
    let target_port: u16 = port_part
        .parse()
        .map_err(|_| format!("invalid target port in '{}'", spec))?;
    if target_port == 0 {
        return Err(format!("target port must be non-zero in '{}'", spec));
    }

    Ok(ForwardRule {
        vsock_port,
        target_addr: format!("{}:{}", host_part, target_port),
    })
}

#[cfg(target_os = "linux")]
mod linux_vsock {
    use super::*;

    const AF_VSOCK: i32 = 40;
    const SOCK_STREAM: i32 = 1;
    const VMADDR_CID_ANY: u32 = u32::MAX;
    const SHUT_WR: i32 = 1;

    #[repr(C)]
    struct SockAddrVm {
        svm_family: u16,
        svm_reserved1: u16,
        svm_port: u32,
        svm_cid: u32,
        svm_zero: [u8; 4],
    }

    extern "C" {
        fn socket(domain: i32, ty: i32, protocol: i32) -> i32;
        fn bind(sockfd: i32, addr: *const SockAddrVm, addrlen: u32) -> i32;
        fn listen(sockfd: i32, backlog: i32) -> i32;
        fn accept(sockfd: i32, addr: *mut SockAddrVm, addrlen: *mut u32) -> i32;
        fn shutdown(sockfd: i32, how: i32) -> i32;
        fn close(fd: i32) -> i32;
    }

    pub fn serve_rule(rule: ForwardRule) -> Result<(), String> {
        let fd = unsafe { socket(AF_VSOCK, SOCK_STREAM, 0) };
        if fd < 0 {
            return Err(format!(
                "socket(AF_VSOCK) failed: {}",
                io::Error::last_os_error()
            ));
        }

        let addr = SockAddrVm {
            svm_family: AF_VSOCK as u16,
            svm_reserved1: 0,
            svm_port: rule.vsock_port,
            svm_cid: VMADDR_CID_ANY,
            svm_zero: [0; 4],
        };

        let bind_rc = unsafe {
            bind(
                fd,
                &addr as *const SockAddrVm,
                std::mem::size_of::<SockAddrVm>() as u32,
            )
        };
        if bind_rc < 0 {
            let err = io::Error::last_os_error();
            unsafe { close(fd) };
            return Err(format!("bind(vsock:{}) failed: {}", rule.vsock_port, err));
        }

        if unsafe { listen(fd, 128) } < 0 {
            let err = io::Error::last_os_error();
            unsafe { close(fd) };
            return Err(format!("listen(vsock:{}) failed: {}", rule.vsock_port, err));
        }

        eprintln!(
            "vsock-bridge: forwarding vsock:{} -> {}",
            rule.vsock_port, rule.target_addr
        );

        loop {
            let mut peer = SockAddrVm {
                svm_family: 0,
                svm_reserved1: 0,
                svm_port: 0,
                svm_cid: 0,
                svm_zero: [0; 4],
            };
            let mut peer_len = std::mem::size_of::<SockAddrVm>() as u32;
            let client_fd = unsafe { accept(fd, &mut peer as *mut SockAddrVm, &mut peer_len) };
            if client_fd < 0 {
                let err = io::Error::last_os_error();
                if err.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                eprintln!("vsock-bridge: accept error on {}: {}", rule.vsock_port, err);
                continue;
            }

            let target = rule.target_addr.clone();
            thread::spawn(move || {
                bridge_connection(client_fd, &target);
            });
        }
    }

    fn bridge_connection(vsock_fd: RawFd, target_addr: &str) {
        let mut vsock_reader = unsafe { File::from_raw_fd(vsock_fd) };
        let Ok(mut vsock_writer) = vsock_reader.try_clone() else {
            return;
        };
        let Ok(mut tcp_reader) = TcpStream::connect(target_addr) else {
            return;
        };
        let Ok(mut tcp_writer) = tcp_reader.try_clone() else {
            return;
        };

        let vsock_raw = vsock_writer.as_raw_fd();
        let to_tcp = thread::spawn(move || {
            let _ = io::copy(&mut vsock_reader, &mut tcp_writer);
            let _ = tcp_writer.shutdown(Shutdown::Write);
        });

        let _ = io::copy(&mut tcp_reader, &mut vsock_writer);
        unsafe {
            let _ = shutdown(vsock_raw, SHUT_WR);
        }
        let _ = to_tcp.join();
    }
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() {
        eprintln!("Usage: vsock-bridge <vsock_port>:<target_host>:<target_port> [...]");
        process::exit(1);
    }

    let mut rules = Vec::with_capacity(args.len());
    for arg in &args {
        match parse_forward_spec(arg) {
            Ok(rule) => rules.push(rule),
            Err(err) => {
                eprintln!("vsock-bridge: {}", err);
                process::exit(1);
            }
        }
    }

    #[cfg(target_os = "linux")]
    {
        let mut handles = Vec::with_capacity(rules.len());
        for rule in rules {
            handles.push(thread::spawn(move || {
                if let Err(err) = linux_vsock::serve_rule(rule) {
                    eprintln!("vsock-bridge: {}", err);
                    process::exit(1);
                }
            }));
        }
        for handle in handles {
            let _ = handle.join();
        }
    }

    #[cfg(not(target_os = "linux"))]
    {
        let _ = rules;
        eprintln!("vsock-bridge: only supported inside Linux guests.");
        process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_valid_forward_spec() {
        let rule = parse_forward_spec("54680:127.0.0.1:54680").unwrap();
        assert_eq!(rule.vsock_port, 54680);
        assert_eq!(rule.target_addr, "127.0.0.1:54680");

        let socks = parse_forward_spec("11080:127.0.0.1:1080").unwrap();
        assert_eq!(socks.vsock_port, 11080);
        assert_eq!(socks.target_addr, "127.0.0.1:1080");
    }

    #[test]
    fn rejects_invalid_forward_specs() {
        assert!(parse_forward_spec("54680:127.0.0.1").is_err());
        assert!(parse_forward_spec("0:127.0.0.1:1080").is_err());
        assert!(parse_forward_spec("11080::1080").is_err());
        assert!(parse_forward_spec("11080:127.0.0.1:0").is_err());
        assert!(parse_forward_spec("abc:127.0.0.1:1080").is_err());
    }
}
