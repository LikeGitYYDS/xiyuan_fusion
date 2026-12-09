//! Android Portal requests use the Wi-Fi network selected by ConnectivityManager.
//! The relay accepts only authenticated GETs for the school's configured default Portal.

pub(crate) fn default_portal_matches(raw: &str) -> bool {
    url::Url::parse(raw).is_ok_and(|url| {
        url.scheme() == "http"
            && url.host_str() == Some("10.1.99.100")
            && url.port_or_known_default() == Some(80)
            && url.path() == "/"
            && url.username().is_empty()
            && url.password().is_none()
            && url.query().is_none()
            && url.fragment().is_none()
    })
}

#[cfg(any(target_os = "android", test))]
fn portal_host_header(port: u16) -> &'static str {
    if port == 80 {
        "10.1.99.100"
    } else {
        "10.1.99.100:801"
    }
}

#[cfg(any(target_os = "android", test))]
fn portal_destination(url: &url::Url) -> Option<std::net::SocketAddr> {
    use std::net::Ipv4Addr;
    if url.scheme() != "http"
        || !url.username().is_empty()
        || url.password().is_some()
        || url.host_str()? != "10.1.99.100"
        || url.fragment().is_some()
    {
        return None;
    }
    let port = url.port_or_known_default()?;
    match (port, url.path()) {
        (80, "/")
        | (
            801,
            "/eportal/portal/login" | "/eportal/portal/logout" | "/eportal/portal/mac/unbind",
        ) => Some((Ipv4Addr::new(10, 1, 99, 100), port).into()),
        _ => None,
    }
}

#[cfg(target_os = "android")]
mod android {
    use super::portal_destination;
    use base64::{engine::general_purpose::STANDARD, Engine};
    use std::{cell::RefCell, io, net::SocketAddr, os::fd::AsRawFd, time::Duration};
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::{TcpListener, TcpSocket, TcpStream},
    };

    thread_local! {
        static ROUTE: RefCell<Option<Route>> = const { RefCell::new(None) };
    }
    struct Route {
        address: SocketAddr,
        token: String,
        task: tokio::task::JoinHandle<()>,
    }
    impl Drop for Route {
        fn drop(&mut self) {
            self.task.abort();
        }
    }

    pub fn bypass_proxy_addr() -> Option<SocketAddr> {
        ROUTE.with(|route| route.borrow().as_ref().map(|r| r.address))
    }

    pub fn proxy() -> Option<reqwest::Proxy> {
        ROUTE.with(|route| {
            let current = route.borrow();
            let current = current.as_ref()?;
            reqwest::Proxy::all(format!("http://{}", current.address))
                .ok()
                .map(|proxy| proxy.basic_auth("portal", &current.token))
        })
    }

    pub fn with_network<T>(
        handle: Option<u64>,
        operation: impl FnOnce() -> Result<T, String>,
    ) -> Result<T, String> {
        let Some(handle) = handle else {
            return operation();
        };
        // A user-configured gateway continues to use the regular client.
        if !super::default_portal_matches(&crate::network::client::PORTAL_URL.load()) {
            return operation();
        }
        let route = crate::infra::async_util::block_on_sync(start(handle))
            .map_err(|_| "无法为校园 Portal 建立 Wi-Fi 连接".to_owned())?;
        ROUTE.with(|slot| slot.replace(Some(route)));
        struct Reset;
        impl Drop for Reset {
            fn drop(&mut self) {
                ROUTE.with(|slot| slot.replace(None));
            }
        }
        let _reset = Reset;
        operation()
    }

    async fn start(handle: u64) -> io::Result<Route> {
        let mut secret = [0_u8; 24];
        getrandom::getrandom(&mut secret)
            .map_err(|_| io::Error::other("random source unavailable"))?;
        let token = hex::encode(secret);
        let authorization = format!("Basic {}", STANDARD.encode(format!("portal:{token}")));
        let listener = TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0)).await?;
        let address = listener.local_addr()?;
        let task = tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                let _ = tokio::time::timeout(
                    Duration::from_secs(16),
                    forward(stream, handle, &authorization),
                )
                .await;
            }
        });
        Ok(Route {
            address,
            token,
            task,
        })
    }

    fn bound_socket(handle: u64) -> io::Result<TcpSocket> {
        let socket = TcpSocket::new_v4()?;
        // Resolve the API 23 symbol at runtime so the app still loads on Android 21/22.
        type Bind = unsafe extern "C" fn(u64, libc::c_int) -> libc::c_int;
        static BIND: std::sync::OnceLock<Option<Bind>> = std::sync::OnceLock::new();
        let bind = BIND
            .get_or_init(|| unsafe {
                let library =
                    libc::dlopen(c"libandroid.so".as_ptr(), libc::RTLD_NOW | libc::RTLD_LOCAL);
                if library.is_null() {
                    return None;
                }
                let function = libc::dlsym(library, c"android_setsocknetwork".as_ptr());
                if function.is_null() {
                    libc::dlclose(library);
                    return None;
                }
                Some(std::mem::transmute::<*mut libc::c_void, Bind>(function))
            })
            .ok_or_else(|| io::Error::other("Android socket binding unavailable"))?;
        if unsafe { bind(handle, socket.as_raw_fd()) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(socket)
    }

    pub async fn connect(handle: u64, address: SocketAddr) -> io::Result<TcpStream> {
        bound_socket(handle)?.connect(address).await
    }

    async fn forward(mut caller: TcpStream, handle: u64, authorization: &str) -> io::Result<()> {
        let mut buffer = Vec::new();
        tokio::time::timeout(Duration::from_secs(1), async {
            while buffer.len() < 8192 {
                let mut portion = [0; 1024];
                let len = caller.read(&mut portion).await?;
                if len == 0 {
                    break;
                }
                buffer.extend_from_slice(&portion[..len]);
                if buffer.ends_with(b"\r\n\r\n") {
                    break;
                }
            }
            Ok::<_, io::Error>(())
        })
        .await??;
        let (address, rewritten) = parse_request(&buffer, authorization)
            .ok_or_else(|| io::Error::other("unrecognized Portal request"))?;
        let mut upstream = tokio::time::timeout(
            Duration::from_secs(3),
            bound_socket(handle)?.connect(address),
        )
        .await??;
        upstream.write_all(rewritten.as_bytes()).await?;
        let mut response = upstream.take(2 * 1024 * 1024);
        tokio::io::copy(&mut response, &mut caller).await?;
        caller.shutdown().await
    }

    fn parse_request(buffer: &[u8], authorization: &str) -> Option<(SocketAddr, String)> {
        let mut headers = [httparse::EMPTY_HEADER; 24];
        let mut request = httparse::Request::new(&mut headers);
        let parsed = request.parse(buffer).ok()?;
        if !matches!(parsed, httparse::Status::Complete(length) if length == buffer.len())
            || request.method != Some("GET")
            || !request.headers.iter().any(|header| {
                header.name.eq_ignore_ascii_case("Proxy-Authorization")
                    && header.value == authorization.as_bytes()
            })
        {
            return None;
        }
        let target = url::Url::parse(request.path?).ok()?;
        let address = portal_destination(&target)?;
        let host = super::portal_host_header(address.port());
        let suffix = target.query().map(|q| format!("?{q}")).unwrap_or_default();
        let rewritten = format!(
            "GET {}{suffix} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
            target.path()
        );
        Some((address, rewritten))
    }
}

#[cfg(target_os = "android")]
pub use android::{bypass_proxy_addr, connect, proxy, with_network};

#[cfg(not(target_os = "android"))]
pub fn with_network<T>(
    _handle: Option<u64>,
    operation: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    operation()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relay_has_no_generic_proxy_route() {
        let allowed = url::Url::parse("http://10.1.99.100:801/eportal/portal/login").unwrap();
        assert_eq!(portal_destination(&allowed).unwrap().port(), 801);
        for address in [
            "http://10.1.99.100:801/other",
            "http://user@10.1.99.100:801/eportal/portal/login",
            "http://10.1.99.101:801/eportal/portal/login",
            "https://10.1.99.100:801/eportal/portal/login",
        ] {
            assert!(portal_destination(&url::Url::parse(address).unwrap()).is_none());
        }
    }
}
#[test]
fn normalizes_default_portal_and_writes_standard_host_headers() {
    for url in [
        "http://10.1.99.100",
        "http://10.1.99.100/",
        "http://10.1.99.100:80/",
    ] {
        assert!(default_portal_matches(url));
    }
    for url in [
        "https://10.1.99.100",
        "http://10.1.99.100:801",
        "http://10.1.99.100/path",
        "http://user@10.1.99.100",
        "http://10.1.99.100.evil.example",
    ] {
        assert!(!default_portal_matches(url));
    }
    assert_eq!(portal_host_header(80), "10.1.99.100");
    assert_eq!(portal_host_header(801), "10.1.99.100:801");
}
