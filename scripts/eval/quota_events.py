"""Interpret the terminal events for fresh CLI sessions; never sum streaming snapshots."""
import json


def events(path):
    if not path.exists():
        return
    for line, raw in enumerate(path.read_bytes().splitlines(), 1):
        try:
            data = json.loads(raw)
        except (ValueError, UnicodeDecodeError):
            continue
        yield line, data


def final_text(path, provider):
    answer = ""
    for _, obj in events(path):
        if provider == "agy" and obj.get("event") == "result":
            answer = obj.get("result", {}).get("response", "")
        if provider == "codex" and obj.get("type") == "item.completed" and obj.get("item", {}).get("type") == "agent_message":
            answer = obj["item"].get("text", "")
    return answer


def evidence(path, provider):
    """Line numbers refer to stdout JSONL from this single fresh process."""
    return event_evidence(events(path), provider)


def event_evidence(stream, provider):
    usage, tools, terminal, reported_model = [], [], [], None
    for line, obj in stream:
        event = obj.get("type") if provider=="codex" else obj.get("event")
        if provider=="codex":
            if event in ("turn.completed","turn.failed","error"):
                terminal.append(dict(line=line,event=event))
                if "usage" in obj:
                    usage.append(dict(line=line,event=event,path="usage",raw=obj["usage"]))
            item = obj.get("item",{})
            if event=="item.completed" and item.get("type") in ("command_execution","file_change","mcp_tool_call","web_search","collab_tool_call"):
                data = {k:v for k,v in item.items() if k in ("id","type","status","command","exit_code","changes","tool","arguments")}
                if "aggregated_output" in item:
                    output = item["aggregated_output"]
                    data.update(output_chars=len(output),output_excerpt=output[:400])
                tools.append(dict(line=line,event=event,**data))
        else:
            if event == "init":
                reported_model = obj.get("init", {}).get("model")
            if event=="result":
                result=obj["result"]
                terminal.append(dict(line=line, event=event, status=result.get("status"), error=result.get("error"),
                                     num_turns=result.get("num_turns"), provider_seconds=result.get("duration_seconds")))
                if "usage" in result:
                    usage.append(dict(line=line,event=event,path="result.usage",raw=result["usage"]))
            if event=="step_update":
                step = obj["step_update"]
                if step.get("step_type")=="tool" and step.get("state") in ("DONE","ERROR","CANCELED","CANCELLED"):
                    info=step.get("tool_info",{})
                    tools.append(dict(line=line,event=event,id=step.get("step_index"),type=info.get("name",step.get("tool_name")),
                                      status=step["state"],parameters=info.get("parameters"),error=info.get("error"),
                                      output_excerpt=str(info.get("output",""))[:400]))
    return dict(usage_events=usage,tool_events=tools,terminal=terminal,reported_model=reported_model)
