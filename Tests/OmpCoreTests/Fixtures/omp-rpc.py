#!/usr/bin/env python3
"""A deterministic protocol peer. Never loads Omp credentials or calls a model."""
import json
import sys

def emit(value):
    print(json.dumps(value, ensure_ascii=False), flush=True)

emit({"type": "ready", "supportedProtocolVersions": [1, 2], "protocolVersion": 1})
thinking = "low"
for line in sys.stdin:
    command = json.loads(line)
    kind = command.get("type")
    response = {"type": "response", "id": command.get("id"), "command": kind, "success": True}
    if kind == "get_state":
        response["data"] = {"sessionId": "fixture-session", "isStreaming": False, "isSettled": True, "thinkingLevel": thinking, "model": {"id": "local-test", "provider": "fixture", "name": "界面检查模型"}}
    elif kind == "get_available_thinking_levels":
        response["data"] = {"levels": ["off", "low", "high", "max"]}
    elif kind == "get_available_models":
        response["data"] = {"models": [{"provider": "fixture", "id": "local-test", "name": "Fixture model"}]}
    elif kind == "set_thinking_level":
        thinking = command["level"]
        response["data"] = {}
    elif kind == "get_messages_page":
        response["data"] = {"messages": [], "totalMessages": 0}
    elif kind == "prompt":
        response["data"] = {"agentInvoked": True}
    elif kind == "failure":
        response.update(success=False, error="fixture refusal", code="session_busy")
    elif kind == "hang":
        continue
    emit(response)
    if kind == "prompt":
        emit({"type": "message_start", "messageId": "u1", "message": {"role": "user", "content": command["message"]}})
        emit({"type": "message_end", "messageId": "a1", "message": {"role": "assistant", "content": [{"type": "text", "text": "你好，公式 $x^2$"}]}})
        emit({"type": "prompt_result", "id": command.get("id"), "status": "completed", "agentInvoked": True, "sessionSettled": True})
        emit({"type": "session_settled"})
