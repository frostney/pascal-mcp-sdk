use anyhow::Result;
use rmcp::{
    ErrorData as Error, RoleServer, ServerHandler,
    model::*,
    service::RequestContext,
    transport::streamable_http_server::{
        StreamableHttpServerConfig, StreamableHttpService, session::local::LocalSessionManager,
    },
};
use serde_json::{Value, json};
use std::{sync::Arc, time::Duration};

#[derive(Clone)]
struct Server;

// A dropped future (even one never resumed after close) must be observed.
struct Exit(u64, &'static str);
impl Drop for Exit {
    fn drop(&mut self) {
        if self.0 != 0 {
            println!("exit {} {}", self.0, self.1);
        }
    }
}

fn tool(name: &str) -> Option<Tool> {
    let (description, input) = match name {
        "progress" => (
            "Send progress updates",
            json!({
                "type":"object","properties":{"count":{"type":"integer"},"pause":{"type":"integer"},"trial":{"type":"integer"}},
                "required":["count","pause","trial"]
            }),
        ),
        "greet" => (
            "Greet a person",
            json!({
                "type":"object","properties":{"name":{"type":"string"}},"required":["name"]
            }),
        ),
        _ => return None,
    };
    Some(Tool::new(
        name.to_string(),
        description,
        Arc::new(input.as_object().unwrap().clone()),
    ))
}

fn answer(v: impl Into<String>) -> CallToolResponse {
    CallToolResponse::from(CallToolResult::success(vec![ContentBlock::text(v.into())]))
}

impl ServerHandler for Server {
    fn get_info(&self) -> ServerConfig {
        let mut cfg = ServerConfig::default();
        cfg.server_info.name = "stream".into();
        cfg.server_info.version = "1".into();
        cfg.capabilities = ServerCapabilities::builder().enable_tools().build();
        cfg
    }
    async fn list_tools(
        &self,
        _: Option<PaginatedRequestParams>,
        _: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, Error> {
        let mut res = ListToolsResult::default();
        res.tools = vec![tool("progress").unwrap(), tool("greet").unwrap()];
        Ok(res)
    }
    fn get_tool(&self, name: &str) -> Option<Tool> {
        tool(name)
    }
    async fn call_tool(
        &self,
        req: CallToolRequestParams,
        ctx: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, Error> {
        let args = req.arguments.unwrap_or_default();
        let invalid = || Error::invalid_params("invalid request", None);
        if req.name == "greet" {
            let name = args
                .get("name")
                .and_then(Value::as_str)
                .ok_or_else(invalid)?;
            return Ok(answer(format!("Hello, {name}!")));
        }
        if req.name != "progress" {
            return Err(invalid());
        }
        let n = |k| args.get(k).and_then(Value::as_u64).ok_or_else(invalid);
        let (count, pause, trial) = (n("count")?, n("pause")?, n("trial")?);
        let mut exit = Exit(trial, "interrupted");
        let token = ctx.meta.get_progress_token().ok_or_else(invalid)?;
        for i in 1..=count {
            if ctx.ct.is_cancelled() {
                exit.1 = "cancelled";
                return Ok(answer("stopped"));
            }
            let p = ProgressNotificationParam::new(token.clone(), i as f64)
                .with_total(count as f64)
                .with_message("tick");
            ctx.peer
                .notify_progress(p)
                .await
                .map_err(|_| Error::internal_error("notification failed", None))?;
            if pause != 0 {
                tokio::select! {
                    _=ctx.ct.cancelled()=>{exit.1="cancelled";return Ok(answer("stopped"));},
                    _=tokio::time::sleep(Duration::from_millis(pause))=>{}
                }
            }
        }
        exit.1 = "completed";
        Ok(answer("done"))
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    let mut cfg = StreamableHttpServerConfig::default();
    cfg.legacy_session_mode = false;
    cfg.json_response = false;
    let service =
        StreamableHttpService::new(|| Ok(Server), LocalSessionManager::default().into(), cfg);
    let router = axum::Router::new().route_service("/mcp", service);
    let port = std::env::args().nth(1).unwrap();
    let socket = tokio::net::TcpListener::bind(format!("127.0.0.1:{port}")).await?;
    axum::serve(socket, router).await?;
    Ok(())
}
