"""Matched loopback server. stdout carries handler-exit acknowledgements only."""

import asyncio
import sys

import uvicorn
from mcp import types
from mcp.server.mcpserver import Context, MCPServer
from pydantic import StrictInt, StrictStr

app = MCPServer("stream", log_level="WARNING")


def text(value: str) -> types.CallToolResult:
    return types.CallToolResult(content=[types.TextContent(type="text", text=value)])


@app.tool(description="Greet a person")
async def greet(name: StrictStr) -> types.CallToolResult:
    return text(f"Hello, {name}!")


@app.tool(description="Send progress updates")
async def progress(
    count: StrictInt, pause: StrictInt, trial: StrictInt, ctx: Context
) -> types.CallToolResult:
    outcome = "interrupted"
    try:
        for i in range(1, count + 1):
            await ctx.report_progress(i, count, "tick")
            if pause:
                await asyncio.sleep(pause / 1000)
        outcome = "completed"
        return text("done")
    except asyncio.CancelledError:
        outcome = "cancelled"
        raise
    finally:
        if trial:
            print("exit", trial, outcome, flush=True)


uvicorn.run(
    app.streamable_http_app(streamable_http_path="/mcp", stateless_http=True, json_response=False),
    host="127.0.0.1",
    port=int(sys.argv[1]),
    log_level="warning",
    access_log=False,
)
