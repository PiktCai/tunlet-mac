// Test-only control service. Authentication outcomes are simulated; SOCKS and
// HTTP framing use the production implementation. Never included in releases.
#[allow(dead_code)]
mod runtime {
    include!("../supervisor.rs");

    pub fn run_fixture() {
        let cfg = Config::load();
        let listener = TcpListener::bind("127.0.0.1:54680").unwrap();
        let mut socks: Option<SocksServer> = None;
        for client in listener.incoming() {
            let mut stream = client.unwrap();
            stream.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            let mut request = Vec::new();
            let mut buffer = [0u8; 4096];
            loop {
                let count = match stream.read(&mut buffer) {
                    Ok(0) | Err(_) => break,
                    Ok(count) => count,
                };
                request.extend_from_slice(&buffer[..count]);
                if request.windows(4).any(|part| part == b"\r\n\r\n")
                    && body_len(&request) >= content_length(&request) {
                    break;
                }
            }
            let text = String::from_utf8_lossy(&request);
            if !authorized(&text, &cfg.token) {
                send_response(&mut stream, 401, r#"{"error":"unauthorized"}"#);
                continue;
            }
            let first = text.lines().next().unwrap_or("");
            let response = if first.starts_with("POST /connect ") {
                r#"{"status":"sms_required","pendingSms":true}"#
            } else if first.starts_with("POST /submit-sms ") {
                if extract_sms_code(request_body(&request)) == "123456" {
                    socks = Some(SocksServer::start("127.0.0.1", 1080, 256, 10, 30,
                        cfg.socks_dns_fallback()).unwrap());
                    r#"{"status":"connected","connected":true}"#
                } else {
                    r#"{"status":"failed","connected":false,"error":"invalid-test-code"}"#
                }
            } else if first.starts_with("POST /disconnect ") {
                socks = None;
                r#"{"status":"disconnected","sdkCode":0,"connected":false}"#
            } else if socks.is_some() {
                r#"{"status":"connected","connected":true}"#
            } else {
                r#"{"status":"disconnected","sdkCode":0,"connected":false}"#
            };
            send_response(&mut stream, 200, response);
        }
    }
}

fn main() {
    runtime::run_fixture();
}
