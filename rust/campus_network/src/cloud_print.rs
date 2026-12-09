use crate::vpn::{self, cas::CasClient, session::WebVpnSession};
use parking_lot::RwLock;
use reqwest::{header, multipart, Client, Response, Url};
use serde_json::{json, Value};
use std::{
    fs::OpenOptions,
    io::{Read, Write},
    path::Path,
    sync::Arc,
    time::Duration,
};

const PRINT: &str = "http://zzwy.cwxu.edu.cn:9130";
const AUTH: &str = "https://kjyy.cwxu.edu.cn";
const BACK: &str = "/client/new/cprintPc/scanDoc.html";
const UPLOAD_BACK: &str = "/api/client/new/cprintPc/printDoc.html";
const MAX_UPLOAD: u64 = 25 * 1024 * 1024;
const MAX_SCAN: u64 = 100 * 1024 * 1024;
const EXPIRED: &str = "云打印会话已失效，请重新连接";

#[derive(Default)]
struct State {
    generation: u64,
    session: Option<Arc<Connection>>,
}

static STATE: RwLock<State> = parking_lot::const_rwlock(State {
    generation: 0,
    session: None,
});

struct Connection {
    direct: Client,
    gateway: Option<Arc<WebVpnSession>>,
    generation: u64,
}

fn url(raw: &str) -> Result<Url, &'static str> {
    Url::parse(raw).map_err(|_| "云打印地址无效")
}

fn same_origin(left: &Url, base: &str) -> bool {
    left.username().is_empty()
        && left.password().is_none()
        && left.fragment().is_none()
        && url(base).is_ok_and(|right| left.origin() == right.origin())
}

fn wrapped_origin(base: &str) -> Result<Url, &'static str> {
    let raw = vpn::wrap_url(&format!("{base}/"), vpn::GATEWAY)
        .map_err(|_| "无法生成云打印 WebVPN 地址")?;
    url(&raw)
}

fn allowed_destination(target: &Url, via_vpn: bool) -> bool {
    if same_origin(target, PRINT) || same_origin(target, AUTH) {
        return true;
    }
    via_vpn
        && same_origin(target, vpn::GATEWAY)
        && [PRINT, AUTH].iter().any(|base| {
            wrapped_origin(base).is_ok_and(|root| target.path().starts_with(root.path()))
        })
}

fn required<'a>(input: &'a Value, name: &str) -> Result<&'a str, &'static str> {
    input
        .get(name)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or("云打印参数缺失")
}

fn code(value: Option<&Value>) -> Option<i64> {
    value.and_then(|v| v.as_i64().or_else(|| v.as_str()?.parse().ok()))
}

fn success(value: Value) -> Result<Value, &'static str> {
    match code(value.get("code")) {
        Some(0) => Ok(value),
        Some(4) => Err(EXPIRED),
        _ => Err("云打印服务未完成请求，请稍后再试"),
    }
}

fn location(response: &Response) -> Result<Url, &'static str> {
    let target = response
        .headers()
        .get(header::LOCATION)
        .and_then(|v| v.to_str().ok())
        .ok_or("云打印缺少授权跳转")?;
    response
        .url()
        .join(target)
        .map_err(|_| "云打印的授权跳转无效")
}

async fn read_json(mut response: Response) -> Result<Value, &'static str> {
    if !response.status().is_success() {
        return Err(if response.status().is_redirection() {
            EXPIRED
        } else {
            "云打印服务暂不可用"
        });
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| "读取云打印失败")? {
        if bytes.len() + chunk.len() > 2 * 1024 * 1024 {
            return Err("云打印返回的数据过大");
        }
        bytes.extend_from_slice(&chunk);
    }
    serde_json::from_slice(&bytes).map_err(|_| "云打印返回了无法识别的数据")
}

impl Connection {
    fn current(&self) -> Result<(), &'static str> {
        if STATE.read().generation != self.generation {
            return Err(EXPIRED);
        }
        if let Some(session) = self.gateway.as_ref() {
            if !vpn::cache::cached().is_some_and(|current| Arc::ptr_eq(session, &current)) {
                return Err("WebVPN 会话已变更，请重新连接云打印");
            }
        }
        Ok(())
    }

    fn request(
        &self,
        method: reqwest::Method,
        target: Url,
    ) -> Result<reqwest::RequestBuilder, &'static str> {
        self.current()?;
        if !allowed_destination(&target, self.gateway.is_some()) {
            return Err("云打印跳转到了未授权地址");
        }
        let request = if let Some(session) = &self.gateway {
            let wrapped = vpn::wrap_url(target.as_str(), vpn::GATEWAY)
                .map_err(|_| "无法生成云打印 WebVPN 地址")?;
            session.wrapped_client_manual().request(method, wrapped)
        } else {
            self.direct.request(method, target)
        };
        Ok(request.timeout(Duration::from_secs(25)))
    }

    fn endpoint(
        &self,
        method: reqwest::Method,
        path: &str,
    ) -> Result<reqwest::RequestBuilder, &'static str> {
        self.request(method, url(&format!("{PRINT}/api/client/{path}"))?)
    }

    async fn authorize(&self, input: &Value) -> Result<Value, &'static str> {
        let entry = self
            .endpoint(reqwest::Method::GET, "Auth/SSoPage")?
            .query(&[("backurl", format!("{PRINT}{BACK}"))]);
        let entry = read_json(send(entry).await?).await?;
        let address = url(required(&entry, "result")?)?;
        if !same_origin(&address, AUTH) || address.path() != "/authcenter/toLoginPage" {
            return Err("云打印授权入口无效");
        }
        let first = send(self.request(reqwest::Method::GET, address)?).await?;
        let redirect = location(&first)?;
        let mut service = service_url(&redirect)?;
        let ticket = match &self.gateway {
            Some(session) => session
                .service_ticket(service.as_str())
                .await
                .map_err(|_| "请重新登录 WebVPN")?,
            None => {
                let user = required(input, "username")?;
                let password = required(input, "password")?;
                let cas = CasClient::new().map_err(|_| "无法连接统一身份认证")?;
                let secret =
                    vpn::rsa::rsa_encrypt_hex(password).map_err(|_| "无法处理统一认证密码")?;
                let login = cas
                    .login_with_captcha(user, &secret, vpn::cas::kaptcha_templates(), 3)
                    .await
                    .map_err(|_| "统一身份认证失败，请检查账号和密码")?;
                cas.sso_ticket(&login.tgt, service.as_str())
                    .await
                    .map_err(|_| "统一身份认证票据获取失败")?
            }
        };
        service.query_pairs_mut().append_pair("ticket", &ticket);
        let mut next = service;
        let mut landed = false;
        for _ in 0..8 {
            let response = send(self.request(reqwest::Method::GET, next)?).await?;
            if response.status().is_success() {
                landed = true;
                break;
            }
            if !response.status().is_redirection() {
                break;
            }
            next = location(&response)?;
        }
        if !landed {
            return Err("云打印授权跳转未完成");
        }
        let check = send(self.endpoint(reqwest::Method::GET, "Auth/Check")?).await?;
        success(read_json(check).await?)
    }

    async fn upload(&self, input: &Value) -> Result<Value, &'static str> {
        let name = required(input, "name")?;
        if name.len() > 255 || name.contains(['/', '\\']) || name.chars().any(char::is_control) {
            return Err("打印文件名无效");
        }
        let file = std::fs::File::open(required(input, "path")?).map_err(|_| "无法读取打印文件")?;
        if !file.metadata().map_err(|_| "无法读取打印文件")?.is_file() {
            return Err("请选择打印文件");
        }
        let mut bytes = Vec::new();
        file.take(MAX_UPLOAD + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| "无法读取打印文件")?;
        if bytes.is_empty() || bytes.len() as u64 > MAX_UPLOAD {
            return Err("请选择不超过 25 MB 的非空文件");
        }
        let copies = input["copies"]
            .as_u64()
            .filter(|n| (1..=20).contains(n))
            .ok_or("打印份数必须为 1 至 20")?;
        let part = multipart::Part::bytes(bytes).file_name(name.to_owned());
        let form = multipart::Form::new()
            .part("szPath", part)
            .text("dwColor", if input["color"] == true { "2" } else { "1" })
            .text(
                "dwPaperId",
                match input["paper"].as_i64() {
                    Some(8) => "8",
                    Some(9) => "9",
                    _ => "-1",
                },
            )
            .text(
                "dwDuplex",
                match input["duplex"].as_i64() {
                    Some(2) => "2",
                    Some(3) => "3",
                    _ => "1",
                },
            )
            .text("dwFrom", "0")
            .text("dwTo", "0")
            .text("dwCopies", copies.to_string())
            .text("BackURL", format!("{PRINT}{UPLOAD_BACK}"));
        let request = self
            .endpoint(reqwest::Method::POST, "CloudPrint/Upload")?
            .multipart(form)
            .timeout(Duration::from_secs(90));
        let response = request
            .send()
            .await
            .map_err(|_| "上传结果暂时未知，请先检查打印任务")?;
        if response.status() == reqwest::StatusCode::PAYLOAD_TOO_LARGE {
            return Err("图书馆云打印拒绝了过大的文件");
        }
        if response.status().is_redirection() {
            let target = location(&response)?;
            if !allowed_destination(&target, self.gateway.is_some()) {
                return Err("上传结果暂时未知，请先检查打印任务");
            }
            return upload_result(&target);
        }
        let result = read_json(response)
            .await
            .map_err(|_| "上传结果暂时未知，请先检查打印任务")?;
        success(result)
    }

    async fn download(&self, input: &Value) -> Result<Value, &'static str> {
        let id = required(input, "jobId")?;
        if id.len() > 128 || id.chars().any(char::is_control) {
            return Err("扫描编号无效");
        }
        let request = self
            .endpoint(reqwest::Method::GET, "Scan/Download")?
            .query(&[("dwJobId", id)])
            .timeout(Duration::from_secs(120));
        let mut response = send(request).await?;
        if !response.status().is_success() {
            return Err(if response.status().is_redirection() {
                EXPIRED
            } else {
                "下载扫描件失败"
            });
        }
        let mime = response
            .headers()
            .get(header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .unwrap_or_default()
            .to_ascii_lowercase();
        if ["text/", "application/json"]
            .iter()
            .any(|kind| mime.starts_with(kind))
            || response
                .content_length()
                .is_some_and(|size| size > MAX_SCAN)
        {
            return Err("扫描件暂不可下载或超过 100 MB");
        }
        let folder = Path::new(required(input, "directory")?);
        let partial = folder.join("scan.part");
        let mut output = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&partial)
            .map_err(|_| "无法创建临时扫描件")?;
        let result = async {
            let mut size = 0;
            while let Some(chunk) = response.chunk().await.map_err(|_| "读取扫描件失败")? {
                self.current()?;
                size += chunk.len() as u64;
                if size > MAX_SCAN {
                    return Err("扫描件超过 100 MB");
                }
                output.write_all(&chunk).map_err(|_| "保存扫描件失败")?;
            }
            if size == 0 {
                return Err("扫描件为空");
            }
            self.current()?;
            Ok(json!({ "size": size }))
        }
        .await;
        drop(output);
        match result {
            Ok(data) if std::fs::rename(&partial, folder.join("scan")).is_ok() => Ok(data),
            result => {
                let _ = std::fs::remove_file(&partial);
                result.and(Err("保存扫描件失败"))
            }
        }
    }
}

fn upload_result(target: &Url) -> Result<Value, &'static str> {
    match target
        .query_pairs()
        .find(|(key, _)| key == "code")
        .and_then(|(_, v)| v.parse::<i64>().ok())
    {
        Some(0) => Ok(json!({"code": 0})),
        Some(4) => Err(EXPIRED),
        Some(_) => Err("图书馆云打印未接受这份文件"),
        None => Err("上传结果暂时未知，请先检查打印任务"),
    }
}

fn service_url(redirect: &Url) -> Result<Url, &'static str> {
    let (_, service) = redirect
        .query_pairs()
        .find(|(key, _)| key == "service")
        .ok_or("统一身份认证缺少服务地址")?;
    let target = url(&service)?;
    if same_origin(&target, AUTH)
        && (target.path() == "/authcenter/doAuth"
            || target.path().starts_with("/authcenter/doAuth/"))
    {
        Ok(target)
    } else {
        Err("统一身份认证服务地址无效")
    }
}

async fn send(request: reqwest::RequestBuilder) -> Result<Response, &'static str> {
    request.send().await.map_err(|_| "无法连接图书馆云打印")
}

pub async fn dispatch(input: &Value) -> Result<Value, String> {
    execute(input).await.map_err(str::to_owned)
}

async fn execute(input: &Value) -> Result<Value, &'static str> {
    let action = required(input, "action")?;
    if action == "close" || action == "connect" {
        let generation = {
            let mut state = STATE.write();
            state.generation += 1;
            state.session = None;
            state.generation
        };
        if action == "close" {
            return Ok(json!({}));
        }
        let gateway = if input["vpn"] == true {
            Some(vpn::cache::cached().ok_or("请先在校园网工具登录 WebVPN")?)
        } else {
            None
        };
        let direct = Client::builder()
            .cookie_store(true)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|_| "无法初始化云打印连接")?;
        let connection = Arc::new(Connection {
            direct,
            gateway,
            generation,
        });
        connection.authorize(input).await?;
        connection.current()?;
        let mut state = STATE.write();
        if state.generation != generation {
            return Err(EXPIRED);
        }
        state.session = Some(connection);
        return Ok(json!({"session": generation}));
    }

    let session = STATE.read().session.clone().ok_or(EXPIRED)?;
    if input["session"].as_u64() != Some(session.generation) {
        return Err(EXPIRED);
    }
    session.current()?;
    let result = match action {
        "validate" => Ok(json!({})),
        "jobs" | "scans" => {
            let path = if action == "jobs" {
                "PrintJob/Get"
            } else {
                "Scan/Get"
            };
            let request = session.endpoint(reqwest::Method::GET, path)?;
            success(read_json(send(request).await?).await?)
        }
        "records" => {
            let begin = required(input, "begin")?;
            let end = required(input, "end")?;
            let page = input["page"]
                .as_u64()
                .filter(|p| (1..=10000).contains(p))
                .ok_or("使用记录页码无效")?;
            let request = session
                .endpoint(reqwest::Method::POST, "Report/DetailPageEx")?
                .json(&json!({"dwBeginDate": begin, "dwEndDate": end,
                    "dwType": match input["type"].as_i64() { Some(2) => 2, Some(4) => 4, _ => 1 },
                    "dwPageNo": page, "dwRowCount": 20}));
            success(read_json(send(request).await?).await?)
        }
        "upload" => session.upload(input).await,
        "download" => session.download(input).await,
        _ => Err("未知云打印操作"),
    };
    session.current()?;
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn permits_only_print_and_authcenter_scopes() {
        let wrapped = wrapped_origin(PRINT).unwrap();
        assert!(allowed_destination(
            &wrapped.join("api/client/Scan/Get").unwrap(),
            true
        ));
        assert!(!allowed_destination(&wrapped, false));
        assert!(!allowed_destination(
            &url("https://webvpn.cwxu.edu.cn/login").unwrap(),
            true
        ));
        assert!(!allowed_destination(
            &url("https://kjyy.cwxu.edu.cn.evil.example/").unwrap(),
            true
        ));
        assert!(!allowed_destination(
            &url("http://name@zzwy.cwxu.edu.cn:9130/").unwrap(),
            true
        ));
        assert!(!allowed_destination(
            &url("http://zzwy.cwxu.edu.cn:9131/").unwrap(),
            false
        ));
    }

    #[test]
    fn tickets_and_upload_results_require_expected_targets_and_codes() {
        let mut redirect = url("https://cas.cwxu.edu.cn/cas/login").unwrap();
        redirect
            .query_pairs_mut()
            .append_pair("service", "https://kjyy.cwxu.edu.cn/authcenter/doAuth/1");
        assert!(service_url(&redirect).is_ok());
        redirect.set_query(Some(
            "service=https%3A%2F%2Fexample.org%2Fauthcenter%2FdoAuth",
        ));
        assert!(service_url(&redirect).is_err());
        let target = url(&format!("{PRINT}{UPLOAD_BACK}?code=0")).unwrap();
        assert!(upload_result(&target).is_ok());
        assert!(upload_result(&url(&format!("{PRINT}{UPLOAD_BACK}?code=oops")).unwrap()).is_err());
        assert!(upload_result(&url(&format!("{PRINT}{UPLOAD_BACK}")).unwrap()).is_err());
    }
}
