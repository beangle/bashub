/* Copyright (C) 2026 Beangle
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

module test.bashub.agent.registry_test;
/// 登记册与现状快照：整份替换、能力排序、重复登录踢旧、断连只摘自己。

import bashub.agent.channel : Envelope, parse, result;
import bashub.agent.history : AgentHistoryStore, AgentSample;
import bashub.agent.registry : AgentRegistry, AgentSession, RequestOutcome;

import core.time : seconds;
import vibe.data.json : Json, parseJsonString;

import std.algorithm.searching : canFind;
import std.algorithm.sorting : sort;
import std.conv : to;

private Envelope envelope(string typ, string at, string body) {
  Envelope message;
  message.typ = typ;
  message.at = at;
  message.body = parseJsonString(body);
  return message;
}

@("hello and reports form the machine snapshot")
unittest {
  auto registry = new AgentRegistry();
  auto session = registry.attach("openurp.prod");

  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","basctl":"0.0.4","bas":"0.14.0","basHome":"/opt/bas",
        "supports":["report:bas","hello","pong","report:os","hello"]}`));
  session.accept(envelope("report:os", "2026-10-16T10:00:02+08:00",
      `{"os":{"name":"Fedora"},"cpu":{"cores":8},"disk":[]}`));
  session.accept(envelope("report:bas", "2026-10-16T10:00:03+08:00",
      `{"instances":[{"id":"platform.server1","http.port":20000}]}`));

  assert(session.host == "app1");
  assert(session.basHome == "/opt/bas");
  assert(session.supports == ["hello", "pong", "report:bas", "report:os"]);
  assert(session.osReport["cpu"]["cores"].get!long == 8);
  assert(session.basReport["instances"].get!(Json[]).length == 1);

  auto status = session.status;
  assert(status["project"].get!string == "openurp.prod");
  assert(status["os"]["os"]["name"].get!string == "Fedora");
  assert(status["osAt"].get!string == "2026-10-16T10:00:02+08:00");
}

@("hello only retains known capabilities and bounded fields") unittest {
  auto registry = new AgentRegistry();
  auto session = registry.attach("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","shell","service:restart","report:os"]}`));
  assert(session.supports == ["hello", "report:os", "service:restart"]);

  string longHost;
  foreach (i; 0 .. 256)
    longHost ~= 'x';
  session.accept(envelope("hello", "2026-10-16T10:00:02+08:00",
      `{"host":"` ~ longHost ~ `","supports":[]}`));
  assert(session.host == "");
}

@("a later report replaces the whole previous one")
unittest {
  auto registry = new AgentRegistry();
  auto session = registry.attach("demo");
  session.accept(envelope("report:os", "2026-10-16T10:00:02+08:00",
      `{"os":{"name":"Fedora"},"cpu":{"cores":8}}`));
  session.accept(envelope("report:os", "2026-10-16T10:00:03+08:00",
      `{"os":{"name":"Rocky"},"mem":{"total":1024}}`));

  assert(session.osReport["os"]["name"].get!string == "Rocky");
  assert(session.osReport["cpu"].type == Json.Type.undefined);
}

@("health reports are bounded and drive the lightweight summary") unittest {
  auto session = new AgentSession("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","basctl":"0.0.4","bas":"0.14.0","supports":["hello","report:health"]}`));
  session.accept(envelope("report:health", "2026-10-16T10:00:02+08:00",
      `{"servers":[{"id":"platform.server1","state":"running"},
        {"id":"portal.server1","state":"stopped"},
        {"id":"bad","state":"shell"},{"id":"","state":"running"}]}`));

  assert(session.healthKnown);
  assert(session.health.length == 2);
  assert(session.health[0].id == "platform.server1");
  assert(session.health[0].state == "running");
  assert(session.health[1].id == "portal.server1");

  auto summary = session.summary;
  assert(summary["running"].get!long == 1);
  assert(summary["stopped"].get!long == 1);
  assert(summary["health"].get!(Json[]).length == 2);
  assert(summary["os"].type == Json.Type.undefined);
}

@("health keeps the micdn version reported by report:os") unittest {
  auto session = new AgentSession("demo");
  session.accept(envelope("report:os", "2026-12-02T10:00:00+08:00",
      `{"micdn":{"active":true,"state":"active","version":"0.4.3"}}`));
  session.accept(envelope("report:health", "2026-12-02T10:01:00+08:00",
      `{"servers":[],"micdn":{"active":true,"state":"active"}}`));
  assert(session.osReport["micdn"]["version"].get!string == "0.4.3");
}

@("summary exposes memory and disk percentages") unittest {
  auto session = new AgentSession("demo");
  session.accept(envelope("report:os", "2026-12-05T10:00:00+08:00",
      `{"mem":{"total":1000,"available":200},
        "disk":[{"mount":"/","total":1000,"available":100},
                {"mount":"/boot","total":1000,"available":10},
                {"mount":"/snap/core20/2922","total":1000,"available":0}]}`));
  auto summary = session.summary;
  assert(summary["memoryPercent"].get!long == 80);
  assert(summary["diskPercent"].get!long == 90);
}

@("health state is derived from basReport for older agents") unittest {
  auto session = new AgentSession("demo");
  session.accept(envelope("report:bas", "2026-10-16T10:00:03+08:00",
      `{"instances":[{"id":"platform.server1"}],"declared":[{"id":"platform.server1"},{"id":"portal.server1"}]}`));
  auto health = session.effectiveHealth;
  assert(health.length == 2);
  assert(health[0].id == "platform.server1");
  assert(health[0].state == "running");
  assert(health[1].id == "portal.server1");
  assert(health[1].state == "stopped");
}

private final class RecordingHistory : AgentHistoryStore {
  string projectId;
  string project;
  AgentSample[] samples;

  void record(string projectId, const(AgentSample)[] samples) {
    this.projectId = projectId;
    this.samples = samples.dup;
  }

  Json query(string projectId, string project, int daysCount) {
    this.projectId = projectId;
    this.project = project;
    return Json(["project": Json(project), "days": Json(cast(long) daysCount)]);
  }
}

@("registry records health and exposes history") unittest {
  auto history = new RecordingHistory();
  auto registry = new AgentRegistry(history);
  auto session = registry.attach("demo", "1001");
  session.accept(envelope("report:health", "2026-10-16T10:00:02+08:00",
      `{"servers":[{"id":"platform.server1","state":"running"}]}`));

  assert(registry.hasHistory);
  registry.recordHealth(session.projectId, session.health);
  assert(history.projectId == "1001");
  assert(history.samples.length == 1);
  assert(history.samples[0].state == "running");
  auto doc = registry.history("1001", "demo", 180);
  assert(history.projectId == "1001");
  assert(history.project == "demo");
  assert(doc["days"].get!long == 180);
}

@("relay master owns logical child sessions on one queue") unittest {
  auto registry = new AgentRegistry();
  auto master = registry.attachRelay("openurp.prod", "1001", "10.0.0.10");
  auto child = registry.attachRelayChild(master, "10.0.0.11");

  assert(registry.find("openurp.prod", "10.0.0.11") is child);
  assert(registry.sessionsOf("openurp.prod").length == 2);

  auto id = child.startRequest("log:read", parseJsonString(`{"instance":"app"}`));
  assert(id.length > 0);
  auto outbound = master.takeOutbound();
  assert(outbound.length == 1, outbound.length.to!string);
  assert(outbound[0].canFind(`"agent":"10.0.0.11"`), outbound[0]);

  // master 断开时，其逻辑子会话一并摘除。
  registry.detach("openurp.prod", "10.0.0.10", master);
  assert(registry.find("openurp.prod", "10.0.0.11") is null);
}

@("group master recommendation is atomic and scoped by group") unittest {
  auto registry = new AgentRegistry();
  auto a = registry.attachRelay("demo", "1", "10.0.0.10", "site-a");
  auto b = registry.attachRelay("demo", "1", "10.0.0.11", "site-a");
  auto lease = registry.recommendMaster("demo", "site-a", "10.0.0.10", seconds(60));
  assert(lease.ip == "10.0.0.10");
  assert(lease.term == 1);
  assert(a.role == "master");

  // another recommendation keeps the valid lease
  auto again = registry.recommendMaster("demo", "site-a", "10.0.0.11", seconds(60));
  assert(again.ip == "10.0.0.10");
  assert(again.term == 1);

  // follower role is not a candidate
  b.role = "follower";
  assert(registry.recommendMaster("demo", "site-a", "10.0.0.11", seconds(60)).ip == "10.0.0.10");
}

@("a new login supersedes the old connection")
unittest {
  auto registry = new AgentRegistry();
  auto first = registry.attach("demo");
  auto second = registry.attach("demo");

  assert(first.superseded);
  assert(first.closeCode == 1008);
  assert(first.closeReason == "superseded");
  assert(!second.superseded);
  assert(registry.find("demo") is second);
  assert(registry.online.length == 1);

  // 旧连接迟到的关闭不能把新连接摘掉
  registry.detach("demo", first.ip, first);
  assert(registry.find("demo") is second);
  registry.detach("demo", second.ip, second);
  assert(registry.find("demo") is null);
}

@("one project keeps one session per server ip") unittest {
  auto registry = new AgentRegistry();
  auto a = registry.attach("openurp.prod", "1001", "10.0.0.10");
  auto b = registry.attach("openurp.prod", "1001", "10.0.0.11");
  assert(registry.online.length == 2);
  assert(!a.superseded && !b.superseded);
  assert(registry.find("openurp.prod", "10.0.0.10") is a);
  assert(registry.find("openurp.prod") is null, "多台时不能只按 project 选");
  auto status = registry.status.get!(Json[]);
  assert(status.length == 2);
  assert(status[0]["ip"].get!string == "10.0.0.10");
  assert(status[1]["ip"].get!string == "10.0.0.11");
  assert(status[0]["projectId"].get!string == "1001");

  // 同一 IP 重连只顶掉自己，另一台不受影响
  auto a2 = registry.attach("openurp.prod", "1001", "10.0.0.10");
  assert(a.superseded);
  assert(!b.superseded);
  assert(registry.online.length == 2);
  assert(registry.find("openurp.prod", "10.0.0.10") is a2);

  // 旧连接迟到的关闭不能摘掉新连接
  registry.detach("openurp.prod", "10.0.0.10", a);
  assert(registry.find("openurp.prod", "10.0.0.10") is a2);
  registry.detach("openurp.prod", "10.0.0.11", b);
  assert(registry.online.length == 1);
}

@("project health merges every online agent before recording") unittest {
  auto history = new RecordingHistory();
  auto registry = new AgentRegistry(history);
  auto a = registry.attach("openurp.prod", "1001", "10.0.0.10");
  a.accept(envelope("report:health", "2026-10-16T10:00:02+08:00",
      `{"servers":[{"id":"portal.server1","state":"running"}]}`));
  auto b = registry.attach("openurp.prod", "1001", "10.0.0.11");
  b.accept(envelope("report:health", "2026-10-16T10:00:03+08:00",
      `{"servers":[{"id":"tools.server1","state":"stopped"}]}`));

  registry.recordProjectHealth("openurp.prod", "1001");
  assert(history.samples.length == 2, "合并两台 agent 的 server");
  string[] ids;
  foreach (sample; history.samples)
    ids ~= sample.id;
  ids.sort;
  assert(ids == ["portal.server1", "tools.server1"]);
}

@("status is sorted and reportNow queues a notice")
unittest {
  auto registry = new AgentRegistry();
  auto prod = registry.attach("openurp.prod");
  auto demo = registry.attach("demo");
  prod.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","pong","report:now","report:os","report:bas"]}`));

  auto status = registry.status;
  assert(status.get!(Json[]).length == 2);
  assert(status[0]["project"].get!string == "demo");
  assert(status[1]["project"].get!string == "openurp.prod");

  assert(registry.reportNow("openurp.prod"));
  assert(!registry.reportNow("missing"));
  auto messages = prod.takeOutbound();
  assert(messages.length == 1);
  assert(parseJsonString(messages[0])["type"].get!string == "report:now");
  assert(demo.takeOutbound().length == 0);
}

@("a result wakes its pending request")
unittest {
  auto session = new AgentSession("demo");
  auto body = Json.emptyObject;
  body["instance"] = Json("platform.server1");
  body["from"] = Json(1L);
  body["to"] = Json(50L);

  auto id = session.startRequest("log:read", body);
  assert(id.length > 0);

  auto outbound = session.takeOutbound();
  assert(outbound.length == 1);
  Envelope request;
  assert(parse(outbound[0], request));
  assert(request.typ == "log:read");
  assert(request.id == id);
  assert(request.body["instance"].get!string == "platform.server1");

  auto data = parseJsonString(`{"total":3,"from":1,"to":2,"lines":["a","b"]}`);
  Envelope reply;
  assert(parse(result(id, true, data, ""), reply));
  session.accept(reply);

  auto answer = session.waitRequest(id, 0.seconds);
  assert(answer.outcome == RequestOutcome.ok);
  assert(answer.data["total"].get!long == 3);
  assert(answer.data["lines"].get!(Json[]).length == 2);
}

@("a missing result times out and a disconnect wakes the waiter")
unittest {
  auto session = new AgentSession("demo");
  auto id = session.startRequest("log:read", Json.emptyObject);
  assert(id.length > 0);
  auto answer = session.waitRequest(id, 0.seconds);
  assert(answer.outcome == RequestOutcome.timeout);
  assert(answer.error.canFind("timed out"));

  id = session.startRequest("log:read", Json.emptyObject);
  session.disconnect();
  answer = session.waitRequest(id, 0.seconds);
  assert(answer.outcome == RequestOutcome.offline);
  assert(answer.error == "agent disconnected");
}

@("a failed result keeps the agent error and an offline registry rejects log reads")
unittest {
  auto session = new AgentSession("demo");
  auto id = session.startRequest("log:read", Json.emptyObject);
  Envelope reply;
  assert(parse(result(id, false, Json(null), "no-log"), reply));
  session.accept(reply);

  auto answer = session.waitRequest(id, 0.seconds);
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error == "no-log");

  id = session.startRequest("service:start", Json.emptyObject);
  auto detailed = parseJsonString(`{"detail":"boom","logTail":["line"],"truncated":false}`);
  assert(parse(result(id, false, detailed, "start-failed"), reply));
  session.accept(reply);
  answer = session.waitRequest(id, 0.seconds);
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error == "start-failed");
  assert(answer.data["detail"].get!string == "boom");
  assert(answer.data["logTail"].get!(Json[])[0].get!string == "line");

  auto registry = new AgentRegistry();
  answer = registry.logRead("missing", "platform.server1", 0, 0, 0.seconds);
  assert(answer.outcome == RequestOutcome.offline);
  answer = registry.agentLog("missing", 0, 0, 0.seconds);
  assert(answer.outcome == RequestOutcome.offline);
}

@("hub commands are gated by hello.supports")
unittest {
  auto registry = new AgentRegistry();
  auto session = registry.attach("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","pong","report:os","report:bas"]}`));

  // 老 agent 没申报 hub 指令：不投递，也不让它收到一条会回 unsupported 的请求。
  assert(!registry.reportNow("demo"));
  auto answer = registry.logRead("demo", "platform.server1", 1, 10, 0.seconds);
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error == "unsupported:log:read");
  assert(session.takeOutbound().length == 0);

  session.accept(envelope("hello", "2026-10-16T10:00:02+08:00",
      `{"host":"app1","supports":["hello","pong","report:now","log:read"]}`));
  assert(registry.reportNow("demo"));
  auto messages = session.takeOutbound();
  assert(messages.length == 1);
  assert(parseJsonString(messages[0])["type"].get!string == "report:now");

  auto tailAnswer = registry.logRead("demo", "platform.server1", 0, 0, 0.seconds, 100);
  assert(tailAnswer.outcome == RequestOutcome.timeout);
  auto tailMessages = session.takeOutbound();
  assert(tailMessages.length == 1);
  assert(parseJsonString(tailMessages[0])["body"]["tail"].get!long == 100);
}

@("service requests are gated and carry only the instance name")
unittest {
  auto registry = new AgentRegistry();
  auto session = registry.attach("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","pong","report:os","report:bas"]}`));

  auto answer = registry.service("demo", "restart", "platform.server1", 0.seconds);
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error == "unsupported:service:restart");
  assert(session.takeOutbound().length == 0);

  session.accept(envelope("hello", "2026-10-16T10:00:02+08:00",
      `{"host":"app1","supports":["hello","pong","service:restart"]}`));
  answer = registry.service("demo", "restart", "platform.server1", 0.seconds);
  assert(answer.outcome == RequestOutcome.timeout);
  auto messages = session.takeOutbound();
  assert(messages.length == 1);
  auto request = parseJsonString(messages[0]);
  assert(request["type"].get!string == "service:restart");
  assert(request["body"]["instance"].get!string == "platform.server1");

  answer = registry.service("missing", "stop", "platform.server1", 0.seconds);
  assert(answer.outcome == RequestOutcome.offline);
  answer = registry.service("demo", "reload", "platform.server1", 0.seconds);
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error == "bad-request");
}

@("agent log requests are gated by hello.supports")
unittest {
  auto registry = new AgentRegistry();
  auto session = registry.attach("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","pong","report:os","report:bas"]}`));

  auto answer = registry.agentLog("demo", 0, 0, 0.seconds);
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error == "unsupported:agent:log");
  assert(session.takeOutbound().length == 0);

  session.accept(envelope("hello", "2026-10-16T10:00:02+08:00",
      `{"host":"app1","supports":["hello","pong","agent:log"]}`));
  answer = registry.agentLog("demo", 0, 0, 0.seconds, 100);
  assert(answer.outcome == RequestOutcome.timeout);
  auto messages = session.takeOutbound();
  assert(messages.length == 1);
  auto request = parseJsonString(messages[0]);
  assert(request["type"].get!string == "agent:log");
  assert(request["body"]["tail"].get!long == 100);
}

@("link mutex is owned by one agent and only the owner can release it") unittest {
  auto registry = new AgentRegistry();
  auto a = registry.attachRelay("demo", "1", "10.0.0.10", "site-a");
  auto b = registry.attachRelay("demo", "1", "10.0.0.11", "site-a");
  auto first = registry.claimLink("demo", "site-a", a.ip, b.ip, seconds(60));
  assert(first.owner == a.ip && first.target == b.ip);
  auto second = registry.claimLink("demo", "site-a", b.ip, a.ip, seconds(60));
  assert(second.owner == a.ip && second.target == b.ip);
  registry.releaseLink("demo", "site-a", b.ip);
  assert(registry.claimLink("demo", "site-a", b.ip, a.ip, seconds(60)).owner == a.ip);
  registry.releaseLink("demo", "site-a", a.ip);
  assert(registry.claimLink("demo", "site-a", b.ip, a.ip, seconds(60)).owner == b.ip);
}


@("link mutex rejects target outside the owner group") unittest {
  auto registry = new AgentRegistry();
  auto a = registry.attachRelay("demo", "1", "10.0.0.10", "site-a");
  auto b = registry.attachRelay("demo", "2", "10.0.0.11", "site-b");
  auto claim = registry.claimLink("demo", "site-a", a.ip, b.ip, seconds(60));
  assert(claim.owner.length == 0);
}

@("link mutex rejects owner as target") unittest {
  auto registry = new AgentRegistry();
  auto a = registry.attachRelay("demo", "1", "10.0.0.10", "site-a");
  auto claim = registry.claimLink("demo", "site-a", a.ip, a.ip, seconds(60));
  assert(claim.owner.length == 0);
}

@("stale session detach keeps the new session link mutex") unittest {
  auto registry = new AgentRegistry();
  auto oldOwner = registry.attachRelay("demo", "1", "10.0.0.10", "site-a");
  auto target = registry.attachRelay("demo", "2", "10.0.0.11", "site-a");
  assert(registry.claimLink("demo", "site-a", oldOwner.ip, target.ip, seconds(60)).owner == oldOwner.ip);
  auto newOwner = registry.attachRelay("demo", "3", "10.0.0.10", "site-a");
  assert(registry.claimLink("demo", "site-a", newOwner.ip, target.ip, seconds(60)).owner == newOwner.ip);
  registry.detach("demo", oldOwner.ip, oldOwner);
  auto after = registry.claimLink("demo", "site-a", target.ip, oldOwner.ip, seconds(60));
  assert(after.owner == newOwner.ip);
}

@("status exposes the current group link mutex on its owner") unittest {
  auto registry = new AgentRegistry();
  auto a = registry.attachRelay("demo", "1", "10.0.0.10", "site-a");
  auto b = registry.attachRelay("demo", "2", "10.0.0.11", "site-a");
  registry.claimLink("demo", "site-a", a.ip, b.ip, seconds(60));
  auto status = registry.status.get!(Json[]);
  auto owner = status[0];
  assert(owner["ip"].get!string == a.ip);
  assert(owner["linkMutex"]["owner"].get!string == a.ip);
  assert(owner["linkMutex"]["target"].get!string == b.ip);
  assert(owner["linkMutex"]["expiresIn"].get!long > 0);
  auto target = status[1];
  assert(target["ip"].get!string == b.ip);
  assert(target["linkMutex"].type == Json.Type.undefined);
}

@("micdnReload requires an online agent that advertises the primitive")
unittest {
  auto registry = new AgentRegistry();
  auto answer = registry.micdnReload("demo");
  assert(answer.outcome == RequestOutcome.offline);

  auto session = registry.attach("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","pong","report:os","report:bas"]}`));
  answer = registry.micdnReload("demo");
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error.canFind("unsupported:micdn:reload"));
}

@("proxyApply requires an online agent that advertises the primitive")
unittest {
  auto registry = new AgentRegistry();
  auto answer = registry.proxyApply("demo", "10.0.0.1", "haproxy", "default");
  assert(answer.outcome == RequestOutcome.offline);

  auto session = registry.attach("demo");
  session.accept(envelope("hello", "2026-10-16T10:00:01+08:00",
      `{"host":"app1","supports":["hello","pong","report:os","report:bas"]}`));
  answer = registry.proxyApply("demo", "", "haproxy", "default");
  assert(answer.outcome == RequestOutcome.failed);
  assert(answer.error.canFind("unsupported:proxy:apply"));
}
