// Linux guest. One existing worker handles both directions. A direction stops
// reading until its buffer drains, bounding memory even when one peer stalls.
use std::io;
use std::os::raw::{c_int, c_short, c_void};
use std::os::unix::io::{AsRawFd, RawFd};
use std::time::{Duration, Instant};

#[repr(C)]
struct PollFd {
    fd: RawFd,
    events: c_short,
    revents: c_short,
}

const IN: c_short = 1;
const OUT: c_short = 4;
const ERR: c_short = 8;
const HUP: c_short = 16;
const NVAL: c_short = 32;
const DONTWAIT: c_int = 0x40;
const NOSIGNAL: c_int = 0x4000;
const SHUT_WR: c_int = 1;

extern "C" {
    fn poll(fds: *mut PollFd, count: usize, timeout: c_int) -> c_int;
    fn recv(fd: RawFd, buf: *mut c_void, len: usize, flags: c_int) -> isize;
    fn send(fd: RawFd, buf: *const c_void, len: usize, flags: c_int) -> isize;
    fn shutdown(fd: RawFd, how: c_int) -> c_int;
}

// Keep the deadline for periodic maintenance without delaying new clients.
pub fn wait_readable(fd: &impl AsRawFd, timeout_ms: c_int) {
    let mut event = PollFd { fd: fd.as_raw_fd(), events: IN, revents: 0 };
    let ready = unsafe { poll(&mut event, 1, timeout_ms) };
    if ready < 0 && io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[derive(Default)]
struct Direction {
    buf: Vec<u8>,
    sent: usize,
    filled: usize,
    eof: bool,
}

impl Direction {
    fn waiting(&self) -> bool {
        self.sent < self.filled
    }

    fn step(&mut self, src: &PollFd, dst: &PollFd) -> io::Result<bool> {
        if self.eof {
            return Ok(false);
        }
        let writing = self.waiting();
        let count = if writing {
            if dst.revents & (OUT | HUP) == 0 {
                return Ok(false);
            }
            let bytes = &self.buf[self.sent..self.filled];
            // SAFETY: both descriptors are borrowed for the duration of copy;
            // the slice is valid until this non-blocking syscall returns.
            unsafe { send(dst.fd, bytes.as_ptr().cast(), bytes.len(), DONTWAIT | NOSIGNAL) }
        } else {
            if src.revents & (IN | HUP) == 0 {
                return Ok(false);
            }
            self.buf.resize(16 * 1024, 0);
            let result = unsafe { recv(src.fd, self.buf.as_mut_ptr().cast(), self.buf.len(), DONTWAIT) };
            self.filled = result.max(0) as usize;
            self.sent = 0;
            result
        };
        if count < 0 {
            let err = io::Error::last_os_error();
            return match err.kind() {
                io::ErrorKind::Interrupted | io::ErrorKind::WouldBlock => Ok(false),
                _ => Err(err),
            };
        }
        if writing {
            if count == 0 {
                return Err(io::ErrorKind::WriteZero.into());
            }
            self.sent += count as usize;
        } else if count == 0 {
            // A request may finish before its response. Drain the reverse
            // direction until EOF or the shared inactivity deadline.
            self.eof = true;
            unsafe { shutdown(dst.fd, SHUT_WR) };
        }
        Ok(true)
    }
}

fn entry(fd: RawFd, read: &Direction, write: &Direction) -> PollFd {
    let mut events = 0;
    if !read.eof && !read.waiting() {
        events |= IN;
    }
    if write.waiting() {
        events |= OUT;
    }
    PollFd { fd, events, revents: 0 }
}

pub fn copy(left: &impl AsRawFd, right: &impl AsRawFd, idle: Duration) -> io::Result<()> {
    let (mut up, mut down) = (Direction::default(), Direction::default());
    let mut last = Instant::now();
    while !up.eof || !down.eof {
        let remaining = idle.saturating_sub(last.elapsed());
        if remaining.is_zero() {
            return Err(io::ErrorKind::TimedOut.into());
        }
        let timeout = remaining.as_millis().clamp(1, c_int::MAX as u128) as c_int;
        let mut fds = [entry(left.as_raw_fd(), &up, &down), entry(right.as_raw_fd(), &down, &up)];
        // Ignore a paused fd (including HUP) until its outstanding buffer
        // drains. Restore real descriptors before propagating a half-close.
        let originals = [fds[0].fd, fds[1].fd];
        for fd in &mut fds {
            if fd.events == 0 {
                fd.fd = -1;
            }
        }
        let ready = unsafe { poll(fds.as_mut_ptr(), fds.len(), timeout) };
        if ready < 0 {
            let err = io::Error::last_os_error();
            if err.kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Err(err);
        }
        if ready == 0 {
            continue;
        }
        if fds.iter().any(|fd| fd.revents & (ERR | NVAL) != 0) {
            return Err(io::ErrorKind::ConnectionAborted.into());
        }
        fds[0].fd = originals[0];
        fds[1].fd = originals[1];
        let sent = up.step(&fds[0], &fds[1])?;
        let received = down.step(&fds[1], &fds[0])?;
        if sent || received {
            last = Instant::now();
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::Shutdown;
    use std::os::unix::net::UnixStream;
    use std::thread;

    #[test]
    fn large_request_half_close_preserves_reply() {
        let (mut client, left) = UnixStream::pair().unwrap();
        let (right, mut server) = UnixStream::pair().unwrap();
        let worker = thread::spawn(move || copy(&left, &right, Duration::from_secs(3)));
        let peer = thread::spawn(move || {
            let mut input = Vec::new();
            server.read_to_end(&mut input).unwrap();
            assert_eq!(input, vec![7; 1024 * 1024 + 3]);
            server.write_all(b"received").unwrap();
        });
        client.write_all(&vec![7; 1024 * 1024 + 3]).unwrap();
        client.shutdown(Shutdown::Write).unwrap();
        let mut response = Vec::new();
        client.read_to_end(&mut response).unwrap();
        assert_eq!(response, b"received");
        peer.join().unwrap();
        worker.join().unwrap().unwrap();
    }

    #[test]
    fn idle_worker_exits() {
        let (_client, left) = UnixStream::pair().unwrap();
        let (right, _server) = UnixStream::pair().unwrap();
        let start = Instant::now();
        assert_eq!(copy(&left, &right, Duration::from_millis(50)).unwrap_err().kind(), io::ErrorKind::TimedOut);
        assert!(start.elapsed() >= Duration::from_millis(50));
    }
}
