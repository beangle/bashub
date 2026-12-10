/* Copyright (C) 2026 Beangle
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

module test.bashub.route_test;
/// 路由契约：URL 形状一旦不对，前端整片页面就是 404。
/// 通用 CRUD 由 beangle.jsonapi 提供，这里验的是 bas hub 自己的端点与装配（资源名是路由参数）。

import bashub.config;
import test.bashub.fixture;
import bashub.resources;
import bashub.route;
import bashub.store;
import bashub.api : resourceApiGroup;
import bashub.agent.channel : Envelope, parse;
import bashub.agent.history : AgentHistoryStore, AgentSample;
import bashub.agent.registry : AgentRegistry;

import beangle.jsonapi.router : RouteOptions;
import beangle.data.resource : Registry;
import beangle.data.value : jsonGet, jsonText;
import beangle.jsonapi.store : Store;

import core.time : MonoTime;

import vibe.data.json : Json, parseJson, parseJsonString;
import vibe.http.common : HTTPMethod;
import vibe.http.server : HTTPServerRequestHandler, createTestHTTPServerRequest, createTestHTTPServerResponse,
  TestHTTPResponseMode;
import vibe.inet.message : InetHeaderMap;
import vibe.inet.url : URL;
import vibe.stream.memory : createMemoryOutputStream, createMemoryStream;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.base64 : Base64;
import std.digest : LetterCase, toHexString;
import std.digest.sha : sha256Of;
import std.string : indexOf;

private struct Exchange {
  int status;
  string body;
  string contentType;
}

private final class FakeAgentHistory : AgentHistoryStore {
  string projectId;
  string project;
  int daysCount;

  void record(string projectId, const(AgentSample)[] samples) {
  }

  Json query(string projectId, string project, int daysCount) {
    this.projectId = projectId;
    this.project = project;
    this.daysCount = daysCount;
    return Json([
      "project": Json(project),
      "from": Json("2026-04-25T00:00:00+08:00"),
      "to": Json("2026-10-22T00:00:00+08:00"),
      "days": Json(cast(long) daysCount),
      "samples": Json([Json([
        "at": Json("2026-10-22T08:00:00+08:00"),
        "servers": Json(["platform.server1": Json("running")])
      ])])
    ]);
  }
}

private Exchange call(HTTPServerRequestHandler router, HTTPMethod method, string url, string body = null) {
  InetHeaderMap headers;
  headers["Accept"] = "application/vnd.api+json";
  if (body.length > 0)
    headers["Content-Type"] = "application/vnd.api+json";
  auto req = createTestHTTPServerRequest(URL(url), method, headers,
      body.length > 0 ? createMemoryStream(cast(ubyte[]) body.dup) : null);
  auto output = createMemoryOutputStream();
  auto res = createTestHTTPServerResponse(output, null, TestHTTPResponseMode.bodyOnly);
  router.handleRequest(req, res);
  Exchange ex;
  ex.status = cast(int) res.statusCode;
  ex.body = cast(string) output.data;
  ex.contentType = res.contentType;
  return ex;
}

private Exchange callWithHeaders(HTTPServerRequestHandler router, HTTPMethod method, string url,
    string[string] headers) {
  InetHeaderMap requestHeaders;
  foreach (key, value; headers)
    requestHeaders[key] = value;
  auto req = createTestHTTPServerRequest(URL(url), method, requestHeaders);
  auto output = createMemoryOutputStream();
  auto res = createTestHTTPServerResponse(output, null, TestHTTPResponseMode.bodyOnly);
  router.handleRequest(req, res);
  Exchange ex;
  ex.status = cast(int) res.statusCode;
  ex.body = cast(string) output.data;
  ex.contentType = res.contentType;
  return ex;
}

private Exchange upload(HTTPServerRequestHandler router, string url, string body,
    string contentType = "multipart/form-data; boundary=bashub-test") {
  InetHeaderMap headers;
  headers["Accept"] = "application/vnd.api+json";
  headers["Content-Type"] = contentType;
  auto req = createTestHTTPServerRequest(URL(url), HTTPMethod.POST, headers,
      createMemoryStream(cast(ubyte[]) body.dup));
  auto output = createMemoryOutputStream();
  auto res = createTestHTTPServerResponse(output, null, TestHTTPResponseMode.bodyOnly);
  router.handleRequest(req, res);
  Exchange ex;
  ex.status = cast(int) res.statusCode;
  ex.body = cast(string) output.data;
  ex.contentType = res.contentType;
  return ex;
}

private string multipartBody(string appId, string xml) {
  return "--bashub-test\r\n" ~
    "Content-Disposition: form-data; name=\"app\"\r\n\r\n" ~ appId ~ "\r\n" ~
    "--bashub-test\r\n" ~
    "Content-Disposition: form-data; name=\"menufile\"; filename=\"menus.xml\"\r\n" ~
    "Content-Type: application/xml\r\n\r\n" ~ xml ~ "\r\n" ~
    "--bashub-test--\r\n";
}

private HTTPServerRequestHandler newRouter(bool authRequired = false, AgentRegistry agents = null) {
  auto reg = hubRegistry();
  return newRouterWith(reg, createHubStore(reg, testDao(reg)), authRequired, agents);
}

private HTTPServerRequestHandler newRouterWith(Registry reg, Store store, bool authRequired = false,
    AgentRegistry agents = null) {
  HubConfig cfg;
  cfg.emsBase = "https://sas.openurp.net";
  cfg.appName = "bas-hub";
  cfg.authRequired = authRequired;
  return buildHubRouter(cfg, reg, store, null, agents);
}

@("API is grouped under /api/bashub by capability")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/configs");
  assert(ex.status == 200, ex.body);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/hub/configs");
  // URLRouter 未匹配时不会自动改写状态码；空响应表示旧前缀确实没有注册处理器。
  assert(ex.body.length == 0, ex.body);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/openurp.prod/config/server",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.body.length == 0, ex.body);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/server",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
}

@("configs is readable before login")
unittest {
  auto ex = call(newRouter(), HTTPMethod.GET, "http://localhost/api/bashub/ems/configs");
  assert(ex.status == 200);
  auto doc = parseJson(ex.body);
  assert(doc["ems_base"].get!string == "https://sas.openurp.net");
  assert(doc["app_name"].get!string == "bas-hub");
}

@("API groups keep ems, config and micdn resources separate")
unittest {
  auto router = newRouter();

  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/search");
  assert(ex.status == 200, ex.body);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/menus/search");
  assert(ex.status == 200, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/channels/search");
  assert(ex.status == 200, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/resources/search");
  assert(ex.status == 200, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/apps/search");
  assert(ex.status == 200, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/app-groups/search");
  assert(ex.status == 200, ex.body);

  // 平台配置资源不再挂在 ems 下。
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/projects/search");
  assert(ex.status == 404, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/apps/search");
  assert(ex.status == 404, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/app-groups/search");
  assert(ex.status == 404, ex.body);

  // micdn 资源既不在 ems，也不在 config 的通用 CRUD 里。
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/cdn-components/search");
  assert(ex.status == 404, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/cdn-components/search");
  assert(ex.status == 404, ex.body);

  // 旧的无域前缀不再兜底
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/projects/search");
  assert(ex.body.length == 0, ex.body);
}

@("generic resource API group follows database table prefix")
unittest {
  foreach (item; hubRegistry().all) {
    auto group = resourceApiGroup(item);
    if (item.table.startsWith("bas.ems_"))
      assert(group == "ems", item.path ~ ": " ~ item.table);
    else if (item.table.startsWith("bas.cfg_"))
      assert(group == "config", item.path ~ ": " ~ item.table);
    else if (item.table.startsWith("bas.cdn_"))
      assert(group == "micdn", item.path ~ ": " ~ item.table);
    else if (item.table.startsWith("bas.mon_"))
      assert(group == "", item.path ~ ": " ~ item.table);
    else
      assert(false, "unclassified resource table: " ~ item.table);
  }
}

@("agent handshake rejects a missing or wrong key before upgrade")
unittest {
  auto router = newRouter();
  string[string] emptyHeaders;
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/channel", emptyHeaders);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/channel", ["Authorization": "Bearer wrong"]);
  assert(ex.status == 401);

  // 正确的 key 会进入协议升级校验；这条测试请求没有 Upgrade 头，因此是 400，而不是 401
  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/channel",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 400);
}

@("agents/status lists only the online connections")
unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);

  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/monitor/agents/status");
  assert(ex.status == 200);
  assert(parseJson(ex.body)["agents"].get!(Json[]).length == 0);

  auto prod = agents.attach("openurp.prod", "1002");
  prod.host = "app1";
  // agent 只上报 gav/context；标题由 hub 按配置里的 webapp → artifact 反查补上
  prod.basReport = parseJsonString(`{
    "instances":[{"id":"prod-farm.app1","pid":100,"http.port":8080,"webapps":[
      {"id":"bas","uri":"gav://org.beangle.bashub:bas-web:0.0.8","context":"/bas"},
      {"id":"otk","uri":"gav://org.beangle.otk:beangle-otk-ws:war:0.0.30","context":"/api/tools"}
    ]}],
    "declared":[
      {"id":"prod-farm.app1","http.port":8080},
      {"id":"prod-farm.app2","http.port":8081,"webapps":[
        {"uri":"gav://org.beangle.bashub:bas-web:0.0.8","context":"/bas"}
      ]}
    ]
  }`);
  agents.attach("openurp.demo").host = "app0";
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/monitor/agents/status");
  assert(ex.status == 200);
  auto list = parseJson(ex.body)["agents"].get!(Json[]);
  assert(list.length == 2);
  assert(list[0]["project"].get!string == "openurp.demo");
  assert(list[1]["host"].get!string == "app1");
  assert(list[1]["projectId"].get!string == "1002", "前端用 projectId 跳到配置详情");

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/monitor/agents/status?project=openurp.prod");
  assert(ex.status == 200);
  auto filtered = parseJson(ex.body)["agents"].get!(Json[]);
  assert(filtered.length == 1);
  assert(filtered[0]["project"].get!string == "openurp.prod");
  assert(list[1]["projectTitle"].get!string == "生产配置", "卡片大标题用 project 的说明");
  // 卡片大标题：按 project 的 org 前缀补上机构展示信息
  assert(list[0]["org"]["name"].get!string == "openurp");
  assert(list[0]["org"]["title"].get!string == "OpenURP 高校教务");
  assert(list[1]["org"]["shortTitle"].get!string == "URP");
  // webapp 标题按配置反查：/bas 命中 artifact 6001，未配置的 /api/tools 不加 title
  auto webapps = list[1]["basReport"]["instances"][0]["webapps"].get!(Json[]);
  assert(webapps[0]["title"].get!string == "BAS 控制台");
  assert(webapps[1]["title"].type == Json.Type.undefined);
  // 停止的实例来自 declared，也要按同样的规则补标题
  auto declared = list[1]["basReport"]["declared"].get!(Json[]);
  auto stoppedApps = declared[1]["webapps"].get!(Json[]);
  assert(stoppedApps[0]["title"].get!string == "BAS 控制台");
}

@("agents/status fills titles for declared-only stopped instances") unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);

  auto person = agents.attach("openurp.prod", "1002");
  person.host = "app1";
  // 全部停止：instances 为空，只剩 declared；标题仍要按 project 的 webapp 配置补上
  person.basReport = parseJsonString(`{
    "instances":[],
    "declared":[{"id":"prod-farm.app1","http.port":8080,"webapps":[
      {"uri":"gav://org.beangle.bashub:bas-web:0.0.8","context":"/bas"}
    ]}]
  }`);

  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/monitor/agents/status");
  assert(ex.status == 200);
  auto list = parseJson(ex.body)["agents"].get!(Json[]);
  assert(list.length == 1);
  auto declared = list[0]["basReport"]["declared"].get!(Json[]);
  auto webapps = declared[0]["webapps"].get!(Json[]);
  assert(webapps[0]["title"].get!string == "BAS 控制台");
}

@("host hardware adopt accepts an online agent snapshot without overwriting capacity")
unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);
  auto session = agents.attach("openurp.prod", "1002", "10.0.0.11");
  session.osAt = "2026-11-23T14:25:43+08:00";
  session.osReport = parseJsonString(`{
    "os":{"name":"CentOS Linux 7","id":"centos","versionId":"7","kernel":"3.10.0","arch":"x86_64"},
    "cpu":{"cores":16,"model":"Xeon Gold 6248"},
    "mem":{"total":34359738368,"available":17179869184},
    "disk":[{"mount":"/","total":107374182400,"available":53687091200}]
  }`);

  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/config/hosts/2001/adopt-agent");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["hardware"]["os"]["id"].get!string == "centos");

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/hosts/2001");
  assert(ex.status == 200, ex.body);
  auto attrs = parseJson(ex.body)["data"]["attributes"];
  assert(attrs["hardware"]["cpu"]["model"].get!string == "Xeon Gold 6248");
  assert(attrs["cores"].get!long == 8);
  assert(attrs["memory"].get!long == 32);
  assert(attrs["hardware"]["disks"][0]["mount"].get!string == "/");
}

@("agents/summary returns health counts without full snapshots") unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);
  auto session = agents.attach("openurp.prod");
  session.host = "app1";
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:health","agent:log"]}}`, hello));
  session.accept(hello);
  Envelope health;
  assert(parse(`{"type":"report:health","at":"2026-10-16T10:00:01+08:00",
      "body":{"servers":[{"id":"platform.server1","state":"running"},
        {"id":"portal.server1","state":"stopped"}]}}`, health));
  session.accept(health);

  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/monitor/agents/summary");
  assert(ex.status == 200, ex.body);
  auto item = parseJson(ex.body)["agents"].get!(Json[])[0];
  assert(item["running"].get!long == 1);
  assert(item["stopped"].get!long == 1);
  assert(item["health"].get!(Json[]).length == 2);
  assert(item["os"].type == Json.Type.undefined);
  assert(item["basReport"].type == Json.Type.undefined);

  agents.attach("openurp.demo").host = "app0";
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/summary?project=openurp.prod");
  assert(ex.status == 200, ex.body);
  auto filtered = parseJson(ex.body)["agents"].get!(Json[]);
  assert(filtered.length == 1);
  assert(filtered[0]["project"].get!string == "openurp.prod");
}

@("agents/endpoints merges the live proxy snapshot with endpoint ips") unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);
  auto session = agents.attach("openurp.prod", "1002", "10.0.0.20");
  Envelope health;
  assert(parse(`{"type":"report:health","at":"2026-10-16T10:00:01+08:00",
      "body":{"servers":[{"id":"platform.server1","state":"running"}],
        "proxy":{"available":true,
          "servers":[{"backend":"app","name":"s1","addr":"10.0.0.11:8080","status":"UP",
                      "checkStatus":"L4OK","lastChangeSeconds":3600},
                     {"backend":"app","name":"s2","addr":"10.0.0.12:8080","status":"DOWN",
                      "checkStatus":"L4CON","lastChangeSeconds":60}]}}}`, health));
  session.accept(health);

  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/endpoints");
  assert(ex.status == 200, ex.body);
  auto nodes = parseJson(ex.body)["nodes"].get!(Json[]);
  assert(nodes.length == 3);
  Json target;
  foreach (node; nodes)
    if (node["ip"].get!string == "10.0.0.20")
      target = node;
  assert(target.type == Json.Type.object);
  assert(target["online"].get!bool);
  assert(target["available"].get!bool);
  assert(!target["stale"].get!bool);
  assert(target["endpoints"].get!(Json[]).length == 1);
  assert(target["servers"].get!(Json[]).length == 2);
}

@("agents/endpoints merges endpoints that share the same proxy ip") unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  assert(store.updateColumns(reg.find("endpoints"), "9002", ["ips": Json("10.0.0.20,10.0.0.30")]));
  auto router = newRouterWith(reg, store);
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/endpoints");
  assert(ex.status == 200, ex.body);
  Json target;
  foreach (node; parseJson(ex.body)["nodes"].get!(Json[]))
    if (node["ip"].get!string == "10.0.0.20")
      target = node;
  assert(target.type == Json.Type.object);
  assert(target["endpoints"].get!(Json[]).length == 2);
}

@("agents/health requests an immediate sample from online agents") unittest {
  auto agents = new AgentRegistry;
  auto session = agents.attach("openurp.prod", "1002", "10.0.0.20");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-11-29T18:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:health"]}}`, hello));
  session.accept(hello);
  auto router = newRouter(false, agents);
  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/health");
  assert(ex.status == 202, ex.body);
}

@("agents/health samples all online projects and reports offline projects") unittest {
  auto agents = new AgentRegistry;
  auto session = agents.attach("openurp.prod", "1002", "10.0.0.20");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-11-29T18:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:health"]}}`, hello));
  session.accept(hello);
  auto router = newRouter(false, agents);
  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/monitor/agents/health");
  assert(ex.status == 202, ex.body);

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/other.prod/health");
  assert(ex.status == 404, ex.body);
}

@("agents/history validates and forwards the query") unittest {
  auto history = new FakeAgentHistory();
  auto router = newRouter(false, new AgentRegistry(history));

  auto noHistory = newRouter(false, new AgentRegistry());
  auto ex = call(noHistory, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/history?days=180");
  assert(ex.status == 503, ex.body);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/history?days=0");
  assert(ex.status == 400, ex.body);
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/history?days=181");
  assert(ex.status == 400, ex.body);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/missing.prod/history?days=180");
  assert(ex.status == 404, ex.body);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/history?days=180");
  assert(ex.status == 200, ex.body);
  assert(history.projectId == "1002");
  assert(history.project == "openurp.prod");
  assert(history.daysCount == 180);
  auto samples = parseJson(ex.body)["samples"].get!(Json[]);
  assert(samples.length == 1);
  assert(samples[0]["servers"]["platform.server1"].get!string == "running");
}

@("agents/log validates the instance and reports an offline node")
unittest {
  auto router = newRouter(false, new AgentRegistry());

  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log?instance=platform.server1");
  assert(ex.status == 404, ex.body);
  assert(parseJson(ex.body)["errors"][0]["status"].get!string == "404");

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log?instance=..%2Fetc%2Fpasswd");
  assert(ex.status == 400);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log?instance=platform.server1&from=x");
  assert(ex.status == 400);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log?instance=platform.server1&tail=-1");
  assert(ex.status == 400);
}

@("agents/log/follow validates parameters and requires log:read")
unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);

  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log/follow?instance=platform.server1");
  assert(ex.status == 404, ex.body);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log/follow?instance=..%2Fetc%2Fpasswd");
  assert(ex.status == 400, ex.body);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log/follow?instance=platform.server1&tail=-1");
  assert(ex.status == 400, ex.body);

  auto session = agents.attach("openurp.prod");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:os","report:bas"]}}`, hello));
  session.accept(hello);
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/log/follow?instance=platform.server1");
  assert(ex.status == 409, ex.body);
  assert(parseJson(ex.body)["errors"][0]["detail"].get!string == "unsupported:log:read");
}

@("agents/agent-log validates parameters and requires agent:log")
unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);

  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/agent-log?tail=100");
  assert(ex.status == 404, ex.body);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/agent-log?from=x");
  assert(ex.status == 400, ex.body);

  auto session = agents.attach("openurp.prod");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:os","report:bas"]}}`, hello));
  session.accept(hello);
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/agent-log?tail=100");
  assert(ex.status == 409, ex.body);
  assert(parseJson(ex.body)["errors"][0]["detail"].get!string == "unsupported:agent:log");
}

@("agents/report queues report:now only when the agent supports it")
unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);

  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/report");
  assert(ex.status == 404, ex.body);

  auto session = agents.attach("openurp.prod");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:os","report:bas"]}}`, hello));
  session.accept(hello);

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/report");
  assert(ex.status == 409, ex.body);
  assert(session.takeOutbound().length == 0);

  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:01+08:00",
      "body":{"host":"app1","supports":["hello","report:now"]}}`, hello));
  session.accept(hello);
  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/report");
  assert(ex.status == 202, ex.body);
  auto messages = session.takeOutbound();
  assert(messages.length == 1);
  assert(parseJson(messages[0])["type"].get!string == "report:now");
}


@("agent commands need ?agent= when one project has several agents") unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);

  auto a = agents.attach("openurp.prod", "1002", "10.0.0.10");
  auto b = agents.attach("openurp.prod", "1002", "10.0.0.20");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:now"]}}`, hello));
  a.accept(hello);
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app2","supports":["hello","report:now"]}}`, hello));
  b.accept(hello);

  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/report");
  assert(ex.status == 409, ex.body);
  assert(parseJson(ex.body)["errors"][0]["detail"].get!string.canFind("?agent="));

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/report?agent=10.0.0.20");
  assert(ex.status == 202, ex.body);
  assert(a.takeOutbound().length == 0);
  assert(b.takeOutbound().length == 1);

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/report?agent=10.0.0.99");
  assert(ex.status == 404, ex.body);
}

@("agents/service validates the action, instance and agent capability")
unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);
  auto body = `{"instance":"platform.server1"}`;

  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/service/reload", body);
  assert(ex.status == 400, ex.body);

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/service/restart", `{}`);
  assert(ex.status == 400, ex.body);

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/service/restart",
      `{"instance":"../etc/passwd"}`);
  assert(ex.status == 400, ex.body);

  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/service/restart", body);
  assert(ex.status == 404, ex.body);

  auto session = agents.attach("openurp.prod");
  Envelope hello;
  assert(parse(`{"type":"hello","at":"2026-10-16T10:00:00+08:00",
      "body":{"host":"app1","supports":["hello","report:os","report:bas"]}}`, hello));
  session.accept(hello);
  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/monitor/agents/openurp.prod/service/restart", body);
  assert(ex.status == 409, ex.body);
  assert(parseJson(ex.body)["errors"][0]["detail"].get!string == "unsupported:service:restart");
}

@("configs.json keeps the webmvc suffix working")
unittest {
  auto ex = call(newRouter(), HTTPMethod.GET, "http://localhost/api/bashub/ems/configs.json");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["app_name"].get!string == "bas-hub");

  ex = call(newRouter(), HTTPMethod.GET, "http://localhost/api/bashub/ems/sessions.json");
  assert(ex.status == 200, ex.body);
}

@("project config/server requires the project key and returns server.xml")
unittest {
  auto router = newRouter();
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/server",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/xml");
  assert(!ex.body.canFind("<hub"));
  assert(ex.body.canFind(`<webapp uri="gav://org.beangle.bashub:bas-web:war:0.0.8"`));
  assert(ex.body.canFind(`<snapshot-repo remote="http://10.0.0.31:8888/maven" token="download-secret"/>`));
  assert(!ex.body.canFind("undertow"));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/server", ["Authorization": "Bearer wrong"]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/server", ["ip": "10.0.0.11"]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/server", string[string].init);
  assert(ex.status == 401);
}

@("SPA can view server, proxy and setline config by project id without the machine token")
unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  auto router = newRouterWith(reg, store);
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/1002/server");
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/xml");
  assert(!ex.body.canFind("<hub"));
  assert(!ex.body.canFind("download-secret"));
  assert(ex.body.canFind(`<snapshot-repo remote="http://10.0.0.31:8888/maven" token="********"/>`));

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/1002/proxy?endpoint=edge-web");
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "text/plain");
  assert(ex.body.canFind("backend prod-farm"));


}

@("project config/proxy requires the project key and returns the selected proxy config")
unittest {
  auto router = newRouter();
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy?endpoint=edge-web",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "text/plain");
  assert(ex.body.canFind("backend prod-farm"));
  assert(ex.body.canFind("map_beg(/etc/haproxy/bas-routes.map)"));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy",
      ["Authorization": "Bearer openurp.prod:fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy",
      ["Authorization": "Bearer beangle.demo:fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy", ["Authorization": "Bearer wrong"]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy", ["ip": "10.0.0.11"]);
  assert(ex.status == 401);
}

@("endpoint list exposes a compact entry summary") unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/endpoints/search?filter[endpoint.project.id]=1002&pageSize=100");
  assert(ex.status == 200, ex.body);
  auto rows = parseJson(ex.body)["data"].get!(Json[]);
  assert(rows.length > 0);
  auto found = false;
  foreach (row; rows) {
    if (row["id"].get!string == "9002") {
      assert(row["attributes"]["entry"].get!string == "80/443", row.toString);
      found = true;
    }
  }
  assert(found);
}

@("proxy bundle is a zip with manifest, config, certificate and key") unittest {
  auto router = newRouter();
  auto auth = ["Authorization": "Bearer openurp.prod:fedcba9876543210fedcba9876543210"];
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy-bundle?engine=haproxy&endpoint=edge-web", auth);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/zip");
  import std.zip : ZipArchive;
  auto zip = new ZipArchive(cast(ubyte[]) ex.body.dup);
  auto manifest = zip.directory["manifest.json"];
  zip.expand(manifest);
  auto manifestText = cast(string) manifest.expandedData;
  auto doc = parseJson(manifestText);
  assert(doc["engine"].get!string == "haproxy");
  assert(doc["endpoint"].get!string == "edge-web");
  assert(doc["files"]["config"]["path"].get!string == "config/haproxy.cfg");
  string readMember(string name) {
    auto member = zip.directory[name];
    zip.expand(member);
    return cast(string) member.expandedData;
  }
  auto config = readMember("config/haproxy.cfg");
  auto routeMap = readMember("config/bas-routes.map");
  auto cert = readMember("certificate/cert.pem");
  auto key = readMember("certificate/key.pem");
  assert(config.canFind("# HAProxy main configuration"));
  assert(config.canFind("bind *:443 ssl crt /etc/haproxy/certs/edge-web.bundle.pem"));
  assert(config.canFind("backend prod-farm"));
  assert(routeMap.canFind("/bas  prod-farm"));
  assert(cert.canFind("BEGIN CERTIFICATE"));
  assert(key.canFind("BEGIN PRIVATE KEY"));
  string sha256Lower(string text) {
    return toHexString!(LetterCase.lower)(sha256Of(text)).idup;
  }
  assert(doc["files"]["config"]["sha256"].get!string == sha256Lower(config));
  assert(doc["files"]["routeMap"]["sha256"].get!string == sha256Lower(routeMap));
  assert(doc["files"]["certificate"]["sha256"].get!string == sha256Lower(cert));
  assert(doc["files"]["privateKey"]["sha256"].get!string == sha256Lower(key));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy-bundle?engine=haproxy&endpoint=edge-web&cert-dir=/etc/custom/certs", auth);
  assert(ex.status == 200, ex.body);
  zip = new ZipArchive(cast(ubyte[]) ex.body.dup);
  auto custom = readMember("config/haproxy.cfg");
  assert(custom.canFind("ssl crt /etc/custom/certs/edge-web.bundle.pem"));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy-bundle?engine=haproxy&endpoint=edge-ip", auth);
  assert(ex.status == 200, ex.body);
  zip = new ZipArchive(cast(ubyte[]) ex.body.dup);
  auto hconfig = readMember("config/haproxy.cfg");
  auto hmap = readMember("config/bas-routes.map");
  assert(hconfig.canFind("backend prod-farm"));
  assert(hconfig.canFind("map_beg(/etc/haproxy/bas-routes.map)"));
  assert(hconfig.canFind("use_backend %[var(req.backend)]"));
  assert(hmap.canFind("/bas  prod-farm"));
  assert(!hconfig.canFind("setline.map"));

  // 管理台按登录会话下载 ZIP，不要求 Project key。
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/projects/1002/proxy-bundle?engine=haproxy&endpoint=edge-web");
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/zip");
  zip = new ZipArchive(cast(ubyte[]) ex.body.dup);
  assert(zip.directory["manifest.json"] !is null);
  assert(zip.directory["config/haproxy.cfg"] !is null);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy-bundle?engine=nginx&endpoint=edge-web", auth);
  assert(ex.status == 400, ex.body);
  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy-bundle?engine=nginx&endpoint=edge-web",
      ["Authorization": "Bearer openurp.prod:wrong"]);
  assert(ex.status == 401);
}

@("proxy bundle rejects endpoints whose engine is not haproxy") unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  assert(store.updateColumns(reg.find("endpoints"), "9001", ["engine": Json("nginx")]));
  auto router = newRouterWith(reg, store);
  auto auth = ["Authorization": "Bearer openurp.prod:fedcba9876543210fedcba9876543210"];
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy-bundle?engine=haproxy&endpoint=edge-web", auth);
  assert(ex.status == 400, ex.body);
}

@("project routes are derived from the live agent bas report") unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  auto agents = new AgentRegistry();
  auto session = agents.attach("openurp.prod", "1002", "10.0.0.20");
  session.basReport = parseJsonString(`{"instances":[{"id":"prod-farm.app1","httpPort":9080,
    "webapps":[{"context":"/bas","urls":["/bas","/context1"]}]}]}`);
  auto router = newRouterWith(reg, store, false, agents);
  auto auth = "Bearer openurp.prod:fedcba9876543210fedcba9876543210";
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/routes?ip=10.0.0.20",
      ["Authorization": auth]);
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  assert(doc["host"].get!string == "www.openurp.net");
  assert(doc["routes"].get!(Json[]).length == 2);
  assert(doc["routes"][0]["prefix"].get!string == "/context1");
  assert(doc["routes"][0]["port"].get!long == 9080);
}

@("project config/setline-manifest requires the key and hashes every downloaded body")
unittest {
  auto router = newRouter();
  auto auth = ["Authorization": "Bearer openurp.prod:fedcba9876543210fedcba9876543210"];
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/setline-manifest?endpoint=edge-web", auth);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/json");
  auto manifestBody = ex.body.idup;
  string sha256Lower(string text) {
    return toHexString!(LetterCase.lower)(sha256Of(text)).idup;
  }
  auto resources = parseJson(manifestBody)["resources"];
  auto proxy = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/proxy/edge-web", auth);
  auto cert = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/endpoints/edge-web/certificate", auth);
  auto key = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/endpoints/edge-web/certificate-key", auth);
  assert(resources["proxy"].get!string == sha256Lower(proxy.body));
  assert(resources["certificate"].get!string == sha256Lower(cert.body));
  assert(resources["certificate-key"].get!string == sha256Lower(key.body));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/setline-manifest",
      ["Authorization": "Bearer openurp.prod:wrong"]);
  assert(ex.status == 401);
}

@("project ems menus resolve the app from deployed artifacts and return xml")
unittest {
  auto router = newRouter();
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/openurp.prod/menus/bas", ["ip": "10.0.0.11"]);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/xml");
  assert(ex.body.canFind(`<resource name="/setting/config.action" title="配置管理" scope="Protected"/>`));
  assert(ex.body.canFind(`<menu indexno="1" name="设置" enName="setting"`));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/openurp.prod/menus/missing", ["ip": "10.0.0.11"]);
  assert(ex.status == 404);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/openurp.prod/menus/bas", ["ip": "192.168.1.1"]);
  assert(ex.status == 404);
}

@("project micdn.xml renders the complete project configuration")
unittest {
  auto router = newRouter();
  auto projectKey = "fedcba9876543210fedcba9876543210";
  // 只有一份配置时无法确定节点也能下发，保持 basctl 原 URL 兼容。
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml", ["Authorization": "Bearer " ~ projectKey]);
  assert(ex.status == 200, ex.body);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31", ["Authorization": "Bearer " ~ projectKey]);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "application/xml");
  assert(ex.body.canFind(
      `<micdn listen="0.0.0.0:8888" home="~" log-file="/var/log/micdn/micdn.log">`));
  assert(ex.body.canFind(`<prune at="03:30" npm-dev-keep="1" maven-snapshot-keep="1"/>`));
  assert(ex.body.canFind(`<maven base="~/maven">`));
  assert(ex.body.canFind(`<remote url="https://repo1.maven.org/maven2"/>`));
  assert(ex.body.canFind(`<auth publish-key="publish-secret" download-key="download-secret" max-size="64M"/>`));
  assert(ex.body.canFind(`<blob base="~/blob" max-size="50M">`));
  assert(ex.body.canFind(`<bucket name="openurp.prod" key="fedcba9876543210fedcba9876543210"/>`));
  assert(ex.body.canFind(`<static base="~/asset">`));
  assert(ex.body.canFind(`<bundle name="bas">`));
  assert(ex.body.canFind(`<jar gav="org.beangle.bashub:bas-web:0.0.8"/>`));
  assert(ex.body.canFind(`<www base="~/www">`));
  assert(ex.body.canFind(`<doc name="manual" npm="@beangle/manual@1.0.0" try-file="index.html"/>`));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31", ["X-Micdn-Token": projectKey]);
  assert(ex.status == 200, ex.body);

  auto basicValue = "prod:" ~ projectKey;
  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31",
      ["Authorization": "Basic " ~ cast(string) Base64.encode(cast(const(ubyte)[]) basicValue)]);
  assert(ex.status == 200, ex.body);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31", ["ip": "10.0.0.11"]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31", ["Authorization": "Bearer wrong"]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31", string[string].init);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.missing/micdn.xml", ["Authorization": "Bearer " ~ projectKey]);
  assert(ex.status == 401);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31",
      ["Authorization": "Bearer " ~ projectKey, "X-Forwarded-Proto": "https",
       "X-Forwarded-Host": "hub.example.com"]);
  assert(ex.status == 200, ex.body);
  assert(ex.body.canFind(`<prune at="03:30" npm-dev-keep="1" maven-snapshot-keep="1"/>`));
}

@("project micdn aggregate exposes one entry per config and preserves secrets on save")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/projects/1002");
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  assert(doc["project"]["qualifiedName"].get!string == "openurp.prod");
  auto configs = doc["configs"].get!(Json[]);
  assert(configs.length == 1);
  auto entry = configs[0];
  assert(entry["id"].get!string == "18001");
  assert(entry["hosts"].get!(Json[]).length == 1);
  assert(entry["endpointIds"].get!(Json[]).length == 2);
  assert(entry["endpoints"].get!(Json[]).length == 2);
  assert(entry["config"].length == 1);
  assert(entry["config"]["listen"].get!string == "0.0.0.0:8888");
  auto settings = doc["settings"];
  assert(settings["capabilities"]["maven"].get!bool);
  assert(settings["auth"]["publishKeySet"].get!bool);
  assert(settings["auth"]["downloadKeySet"].get!bool);
  assert(settings["auth"].length == 3);
  assert(settings["blob"].length == 1);
  assert(settings["devRoot"].get!string == "http://hub.example.com");
  assert(doc["project"]["keyMasked"].get!string == "fe**10");
  assert(entry["bindings"].get!(Json[]).length == 2);
  assert(doc["components"].get!(Json[]).length == 2);
  assert(entry["xml"].get!string.canFind(`<prune at="03:30"`));
  assert(entry["xml"].get!string.canFind(`publish-key="********"`));
  assert(entry["xml"].get!string.canFind(`<bucket name="openurp.prod" key="fe**10"/>`));
  assert(!entry["xml"].get!string.canFind("publish-secret"));
  assert(!entry["xml"].get!string.canFind("fedcba9876543210fedcba9876543210"));

  auto body = Json.emptyObject;
  body["hosts"] = entry["hosts"];
  body["endpointIds"] = entry["endpointIds"];
  body["config"] = entry["config"];
  auto savedBindings = entry["bindings"].get!(Json[]);
  savedBindings[0]["mountName"] = Json("ignored-mount");
  body["bindings"] = Json(savedBindings);
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/configs/18001", body.toString);
  assert(ex.status == 200, ex.body);

  // 项目设置回存时只带 keySet 标记，密钥应保留。
  auto settingsBody = Json.emptyObject;
  settingsBody["config"] = settings;
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/settings", settingsBody.toString);
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["settings"]["auth"]["publishKeySet"].get!bool);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
  assert(ex.body.canFind(`home="~"`));
  assert(ex.body.canFind(`publish-key="publish-secret"`));
  assert(ex.body.canFind(`download-key="download-secret"`));
  assert(ex.body.canFind(`<bucket name="openurp.prod" key="fedcba9876543210fedcba9876543210"/>`));
  assert(ex.body.canFind(`<bundle name="bas">`));
  assert(!ex.body.canFind("ignored-mount"));

  auto cleared = settings;
  cleared["auth"] = Json(["maxSize": Json("64M"), "publishKey": Json(""), "downloadKey": Json("")]);
  settingsBody["config"] = cleared;
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/settings", settingsBody.toString);
  assert(ex.status == 200, ex.body);
  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.31",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
  // 下载 key 由 bashub 自动生成；清空后下次下发会重新生成，但不恢复 publish key。
  assert(ex.body.canFind("<auth"));
  assert(ex.body.canFind("download-key=\"openurp.prod."));
  assert(!ex.body.canFind("publish-key="));
}

@("project micdn reload is scoped to one registered host")
unittest {
  auto router = newRouter();

  // 未登记的节点与不存在的 Project 都是 404，不会向别的节点发 reload。
  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/projects/1002/hosts/10.0.0.99/reload", `{}`);
  assert(ex.status == 404, ex.body);
  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/projects/9999/hosts/10.0.0.31/reload", `{}`);
  assert(ex.status == 404, ex.body);

  // 已登记节点只回一条结果；没有 agent 会话时 ok=false，但整体仍是 200。
  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/projects/1002/hosts/10.0.0.31/reload", `{}`);
  assert(ex.status == 200, ex.body);
  auto entries = parseJson(ex.body)["data"].get!(Json[]);
  assert(entries.length == 1);
  assert(entries[0]["host"].get!string == "10.0.0.31");
  assert(!entries[0]["ok"].get!bool);
}

@("project micdn config rejects endpoints already bound to another config")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/projects/1002/configs",
      `{"config":{"listen":"0.0.0.0:8888"}}`);
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  auto configs = doc["configs"].get!(Json[]);
  assert(configs.length == 2);
  auto created = configs[1];
  auto body = Json.emptyObject;
  body["hosts"] = Json([Json("10.0.0.32")]);
  body["endpointIds"] = Json([Json("9001")]);
  body["config"] = created["config"];
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/configs/" ~ created["id"].get!string,
      body.toString);
  assert(ex.status == 400, ex.body);
  assert(ex.body.canFind("endpoint 已被配置"));
}

@("project micdn machine download selects the config by host")
unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  auto second = Json(["listen": Json("0.0.0.0:9999")]);
  assert(store.insertColumns(reg.find("micdn-configs"), [
    "project": Json("1002"), "hosts": Json([Json("10.0.0.32")]),
    "endpoint_ids": Json.emptyArray, "config": second, "components": Json.emptyArray,
  ]).length > 0);
  auto router = newRouterWith(reg, store);
  auto key = "fedcba9876543210fedcba9876543210";
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.32",
      ["Authorization": "Bearer " ~ key]);
  assert(ex.status == 200, ex.body);
  assert(ex.body.canFind(`<micdn listen="0.0.0.0:9999"`));
  // 下载 key 是项目级的，与选中哪份配置无关。
  assert(ex.body.canFind(`download-key="download-secret"`));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/openurp.prod/micdn.xml?host=10.0.0.99",
      ["Authorization": "Bearer " ~ key]);
  assert(ex.status == 404, ex.body);
}

@("project micdn config rejects a host already used by another config")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/projects/1002/configs",
      `{"config":{"listen":"0.0.0.0:8888"}}`);
  assert(ex.status == 200, ex.body);
  auto created = parseJson(ex.body)["configs"][1];
  auto body = Json.emptyObject;
  body["hosts"] = Json([Json("10.0.0.31")]);
  body["endpointIds"] = Json([Json("9001")]);
  body["config"] = created["config"];
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/configs/" ~ created["id"].get!string,
      body.toString);
  assert(ex.status == 400, ex.body);
  assert(ex.body.canFind("节点 IP 已被配置"));
}

@("project micdn config rejects duplicated mount names of the same kind")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/components",
      `{"kind":"static_bundle","name":"bas-copy","mountName":"bas",
        "spec":{"sources":[{"kind":"jar","ref":"org.beangle.bashub:bas-web:0.0.8","inner":""}]}}`);
  assert(ex.status == 201, ex.body);
  auto staticCopy = parseJson(ex.body)["data"]["id"].get!string;

  auto doc = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/projects/1002").body);
  auto body = Json.emptyObject;
  body["hosts"] = Json([Json("10.0.0.31")]);
  body["endpointIds"] = Json([Json("9001"), Json("9002")]);
  body["config"] = doc["configs"][0]["config"];

  // 两个 static 组件挂到同一个名字上会生成同名的 <bundle>。
  body["bindings"] = Json([Json(["componentId": Json("17001")]), Json(["componentId": Json(staticCopy)])]);
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/configs/18001", body.toString);
  assert(ex.status == 400, ex.body);
  assert(ex.body.canFind("挂载名重复"));

  // static 挂 /static/<name>/、www 挂 /<name>/，同类才冲突。
  ex = call(router, HTTPMethod.POST,
      "http://localhost/api/bashub/micdn/components",
      `{"kind":"www_doc","name":"bas-doc","mountName":"bas",
        "spec":{"source":{"kind":"npm","ref":"@beangle/manual@1.0.0","inner":"dist"},"tryFile":"index.html"}}`);
  assert(ex.status == 201, ex.body);
  auto wwwCopy = parseJson(ex.body)["data"]["id"].get!string;
  body["bindings"] = Json([Json(["componentId": Json("17001")]), Json(["componentId": Json(wwwCopy)])]);
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/configs/18001", body.toString);
  assert(ex.status == 200, ex.body);
}

@("project micdn returns 404 for missing projects")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/projects/9999");
  assert(ex.status == 404, ex.body);

  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/micdn/projects/9999/configs",
      `{"config":{"listen":"0.0.0.0:8888"}}`);
  assert(ex.status == 404, ex.body);
}

@("project without micdn config has no config entry")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/projects/1001");
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  assert(doc["project"]["keySet"].get!bool);
  assert(doc["configs"].get!(Json[]).length == 0);
}

@("webapp libs folds pasted newlines into commas")
unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  auto router = newRouterWith(reg, store);
  auto body = parseJsonString(`{"data":{"type":"webapps","id":"7001","attributes":{"libs":"a:b:1\nc:d:2"}}}`);
  auto ex = call(router, HTTPMethod.PATCH, "http://localhost/api/bashub/config/webapps/7001", body.toString);
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["data"]["attributes"]["libs"].get!string == "a:b:1,c:d:2");
}

@("servers expose qualified name and host ip for deployment pickers")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/servers/search?filter[server.farm.id]=4001&include=farm,host");
  assert(ex.status == 200, ex.body);
  auto rows = parseJson(ex.body)["data"].get!(Json[]);
  assert(rows.length == 2);
  // 应用部署的「运行在」用 qualifiedName + hostIp 显示，避免不同群集的同名 server 混淆
  assert(rows[0]["attributes"]["qualifiedName"].get!string == "prod-farm.app1");
  assert(rows[0]["attributes"]["hostIp"].get!string == "10.0.0.11");
  assert(rows[0]["attributes"]["displayName"].get!string == "prod-farm.app1 (10.0.0.11)");
}

@("endpoint certificates are managed by session and downloadable by token") unittest {
  auto reg = hubRegistry();
  auto store = createHubStore(reg, testDao(reg));
  auto cert = "-----BEGIN CERTIFICATE-----\nCERT\n-----END CERTIFICATE-----";
  auto cert2 = "-----BEGIN CERTIFICATE-----\nCERT2\n-----END CERTIFICATE-----";
  auto key = "-----BEGIN PRIVATE KEY-----\nKEY\n-----END PRIVATE KEY-----";
  assert(store.updateColumns(reg.find("endpoints"), "9002", [
    "certificate": Json(cert), "private_key": Json(key),
  ]));
  auto router = newRouterWith(reg, store);

  // 管理台专用端点：回公钥与「私钥是否已设置」，绝不回私钥原文
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate");
  assert(ex.status == 200, ex.body);
  auto info = parseJson(ex.body);
  assert(info["certificate"].get!string == cert);
  assert(info["keySet"].get!bool);
  assert(!ex.body.canFind("PRIVATE KEY"));

  // PATCH 只换公钥：私钥留空保持原值；再单独保存新私钥。
  auto body = Json.emptyObject;
  body["certificate"] = Json(cert2);
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate", body.toString);
  assert(ex.status == 200, ex.body);
  auto cert2Pem = cert2 ~ "\n";
  auto updated = parseJson(ex.body);
  assert(updated["certificate"].get!string == cert2Pem);
  assert(updated["keySet"].get!bool);

  body["certificateNotAfter"] = Json("2030-01-01T00:00:00Z");
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate", body.toString);
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["certificateNotAfter"].get!string == "2030-01-01T00:00:00Z");
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate");
  assert(parseJson(ex.body)["certificateNotAfter"].get!string == "2030-01-01T00:00:00Z");

  auto newKey = "-----BEGIN PRIVATE KEY-----\nNEWKEY\n-----END PRIVATE KEY-----";
  body["privateKey"] = Json(newKey);
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate", body.toString);
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["keySet"].get!bool);
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["keySet"].get!bool);

  // 非法 PEM 拒绝
  body["certificate"] = Json("not a certificate");
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/config/projects/1002/endpoints/edge-ip/certificate", body.toString);
  assert(ex.status == 400, ex.body);

  // setline 的机器端点按 Project key + endpoint 下载
  auto url = "http://localhost/api/bashub/config/openurp.prod/endpoints/edge-ip/certificate";
  ex = call(router, HTTPMethod.GET, url);
  assert(ex.status == 401, ex.body);
  auto auth = ["Authorization": "Bearer openurp.prod:fedcba9876543210fedcba9876543210"];
  ex = callWithHeaders(router, HTTPMethod.GET, url, auth);
  assert(ex.status == 200, ex.body);
  assert(ex.body == cert2Pem);
  ex = callWithHeaders(router, HTTPMethod.GET, url ~ "-key", auth);
  assert(ex.status == 200, ex.body);
  assert(ex.body == newKey ~ "\n");
  ex = callWithHeaders(router, HTTPMethod.GET, url ~ "-key",
      ["Authorization": "Bearer openurp.prod:wrong"]);
  assert(ex.status == 401, ex.body);
}

@("cdn component CRUD validates static and www specs")
unittest {
  auto router = newRouter();

  auto create = parseJsonString(`{"kind":"static_bundle","name":"test-bundle","mountName":"demo-bundle","remark":"测试",
      "spec":{"sources":[{"kind":"jar","ref":"org.example:demo:1.0.0","inner":""}]}}`);
  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/micdn/components", create.toString);
  assert(ex.status == 201, ex.body);
  auto bundle = parseJson(ex.body)["data"];
  auto bundleId = bundle["id"].get!string;
  assert(bundle["kind"].get!string == "static_bundle");
  assert(bundle["mountName"].get!string == "demo-bundle");
  assert(bundle["spec"]["sources"].get!(Json[]).length == 1);

  auto noMount = parseJsonString(`{"kind":"static_bundle","name":"missing-mount",
      "spec":{"sources":[{"kind":"jar","ref":"org.example:demo:1.0.0"}]}}`);
  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/micdn/components", noMount.toString);
  assert(ex.status == 400, ex.body);
  assert(parseJson(ex.body)["errors"][0]["source"]["parameter"].get!string == "mountName");

  auto mixed = parseJsonString(`{"kind":"static_bundle","name":"bad-bundle","mountName":"bad-bundle",
      "spec":{"sources":[
        {"kind":"jar","ref":"org.example:demo:1.0.0"},
        {"kind":"dir","ref":"/srv/static"}]}}`);
  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/micdn/components", mixed.toString);
  assert(ex.status == 400, ex.body);
  assert(parseJson(ex.body)["errors"][0]["source"]["parameter"].get!string.canFind("spec.sources"));

  auto badWww = parseJsonString(`{"kind":"www_doc","name":"bad-doc","mountName":"bad-doc",
      "spec":{"source":{"kind":"npm","ref":"demo@1.0.0"},"autoDeploy":true}}`);
  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/micdn/components", badWww.toString);
  assert(ex.status == 400, ex.body);

  auto retiredBucket = parseJsonString(`{"kind":"blob_bucket","name":"retired","mountName":"retired",
      "spec":{"key":"old","publicImages":true}}`);
  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/micdn/components", retiredBucket.toString);
  assert(ex.status == 400, ex.body);
  assert(parseJson(ex.body)["errors"][0]["source"]["parameter"].get!string == "kind");

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/components/" ~ bundleId);
  assert(ex.status == 200, ex.body);
  auto detail = parseJson(ex.body);
  assert(detail["data"]["id"].get!string == bundleId);
  assert(detail["deployments"].type == Json.Type.array);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/components/17001");
  assert(ex.status == 200, ex.body);
  auto bound = parseJson(ex.body);
  assert(bound["data"]["name"].get!string == "bas-static");
  assert(bound["deployments"].get!(Json[]).length > 0);
  assert(bound["deployments"][0]["version"].get!string == "0.0.8");

  // 绑定到 Project 后再删除组件：删除组件必须同时清掉 Project 的绑定。
  auto projectDoc = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/micdn/projects/1002").body);
  auto entry = projectDoc["configs"][0];
  auto bindBody = Json.emptyObject;
  bindBody["hosts"] = entry["hosts"];
  bindBody["endpointIds"] = entry["endpointIds"];
  bindBody["config"] = entry["config"];
  bindBody["bindings"] = Json([Json(["componentId": Json(bundleId)])]);
  ex = call(router, HTTPMethod.PATCH,
      "http://localhost/api/bashub/micdn/projects/1002/configs/" ~ entry["id"].get!string,
      bindBody.toString);
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["configs"][0]["bindings"].get!(Json[]).length == 1);

  ex = call(router, HTTPMethod.DELETE, "http://localhost/api/bashub/micdn/components/" ~ bundleId);
  assert(ex.status == 200, ex.body);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/projects/1002");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["configs"][0]["bindings"].get!(Json[]).length == 0);
  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/micdn/components");
  assert(ex.status == 200, ex.body);
  foreach (component; parseJson(ex.body)["data"].get!(Json[]))
    assert(component["id"].get!string != bundleId);
}

@("project host script resolves the host ip and returns shell text")
unittest {
  auto router = newRouter();
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/script/10.0.0.11", ["ip": "10.0.0.10"]);
  assert(ex.status == 200, ex.body);
  assert(ex.contentType == "text/x-shellscript");
  assert(ex.body.canFind("#!/bin/bash"));
  assert(ex.body.canFind("java -version"));
  assert(ex.body.canFind("node --version"));
  assert(ex.body.indexOf("java -version") < ex.body.indexOf("node --version"));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/script/10.0.0.12", ["ip": "10.0.0.10"]);
  assert(ex.status == 200, ex.body);
  assert(ex.body.canFind("#!/bin/bash"));
  assert(!ex.body.canFind("java -version"));

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/script/10.0.0.10", ["ip": "10.0.0.11"]);
  assert(ex.status == 404);

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/script/10.0.0.11", ["ip": "192.168.1.1"]);
  assert(ex.status == 404);
}

@("search/list/info/delete CRUD routes")
unittest {
  auto router = newRouter();

  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/search?page[size]=1");
  assert(ex.status == 200);
  auto doc = parseJson(ex.body);
  assert(doc["data"].length == 1);
  assert(doc["meta"]["page"]["total"].get!long == 2);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/1001");
  assert(ex.status == 200);
  assert(parseJson(ex.body)["data"]["attributes"]["name"].get!string == "demo");

  ex = call(router, HTTPMethod.DELETE, "http://localhost/api/bashub/config/hosts/2001");
  assert(ex.status == 200);
  assert(parseJson(ex.body)["success"].get!bool == true);
}

@("relation filters, include and derived attributes go through the framework")
unittest {
  auto router = newRouter();
  // 属性名（camelCase）过滤：前端发的就是这种
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/projects/search?filter%5Borg.name%5D=openurp&include=org");
  assert(ex.status == 200);
  auto doc = parseJson(ex.body);
  assert(doc["meta"]["page"]["total"].get!long == 1);
  assert(doc["data"][0]["attributes"]["qualifiedName"].get!string == "openurp.prod");
  assert(doc["included"][0]["type"].get!string == "organizations");

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/hosts/search?filter%5Bproject%5D=1002&sort=name");
  assert(parseJson(ex.body)["meta"]["page"]["total"].get!long == 2);

  // 前端统一带实体别名与引用主键（`filter[project.name]` / `filter[webapp.project.id]`）
  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/projects/search?filter%5Bproject.name%5D=demo&sort=project.name");
  assert(parseJson(ex.body)["meta"]["page"]["total"].get!long == 1);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/resources/search?filter%5Bresource.scope%5D=Private");
  assert(parseJson(ex.body)["meta"]["page"]["total"].get!long == 1);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/platform-feature-scripts/search" ~
      "?filter%5BplatformFeatureScript.feature.id%5D=8001");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["meta"]["page"]["total"].get!long == 1);

  ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/webapps/search?filter%5Bwebapp.project.id%5D=1002" ~
      "&include=artifact,targets,targets.host");
  auto webapps = parseJson(ex.body);
  assert(webapps["meta"]["page"]["total"].get!long == 1);
  assert(webapps["data"][0]["attributes"]["urls"].get!(Json[]).length == 1);
  assert(webapps["data"][0]["relationships"]["targets"]["data"].get!(Json[]).length == 2);
  bool includedServer;
  bool includedHost;
  foreach (item; webapps["included"].get!(Json[])) {
    if (item["type"].get!string == "servers")
      includedServer = true;
    if (item["type"].get!string == "hosts")
      includedHost = true;
  }
  assert(includedServer);
  assert(includedHost);
}

@("post creates a row and returns 201")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/config/organizations",
      `{"data":{"type":"organizations","attributes":{"name":"neworg","title":"新机构"}}}`);
  assert(ex.status == 201);
  auto doc = parseJson(ex.body);
  assert(doc["data"]["attributes"]["name"].get!string == "neworg");
  // 新建后立刻能在列表里查到
  auto list = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/organizations/search?filter[name]=neworg");
  assert(list.status == 200);
  assert(parseJson(list.body)["meta"]["page"]["total"].get!long == 1);
  auto all = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/organizations/search");
  assert(parseJson(all.body)["meta"]["page"]["total"].get!long == 3);
}

@("patch updates and 404s on a missing id")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.PATCH, "http://localhost/api/bashub/config/organizations/1",
      `{"data":{"type":"organizations","attributes":{"title":"改名"}}}`);
  assert(ex.status == 200);
  assert(parseJson(ex.body)["data"]["attributes"]["title"].get!string == "改名");

  ex = call(router, HTTPMethod.PATCH, "http://localhost/api/bashub/config/organizations/9999",
      `{"data":{"type":"organizations","attributes":{"title":"x"}}}`);
  assert(ex.status == 404);
  assert(parseJson(ex.body)["errors"][0]["status"].get!string == "404");
}

@("unknown resource and unknown filter give 404/400")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/nothings/search");
  assert(ex.status == 404);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/organizations/search?filter[nope]=1");
  assert(ex.status == 400);
  assert(parseJson(ex.body)["errors"][0]["source"]["parameter"].get!string == "filter[nope]");
}

@("sessions endpoints")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/sessions");
  assert(ex.status == 200);
  assert(parseJson(ex.body)["code"].get!string == "demo");

  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/ems/sessions/logout");
  assert(ex.status == 200);
  assert(parseJson(ex.body)["logoutUrl"].get!string == "https://sas.openurp.net/cas/logout");
}

@("reset-key rotates the project key and returns the new one")
unittest {
  auto router = newRouter();
  auto before = parseJson(call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/1001").body);
  auto oldKey = before["data"]["attributes"]["key"].get!string;

  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/config/projects/1001/reset-key");
  assert(ex.status == 200);
  // 与 Scala 侧 ProjectWS.resetKey 同形：扁平的 {id, key}
  auto doc = parseJson(ex.body);
  assert(doc["id"].get!string == "1001");
  auto key = doc["key"].get!string;
  assert(key.length == 32);
  assert(isHex(key));
  // 重置即吊销：key 真的换了，而且落到了行上（详情里读到的就是新 key）
  assert(key != oldKey);
  auto after = parseJson(call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/projects/1001").body);
  assert(after["data"]["attributes"]["key"].get!string == key);
}

@("reset-key 404s on a missing project")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/config/projects/9999/reset-key");
  assert(ex.status == 404);
  assert(parseJson(ex.body)["errors"][0]["status"].get!string == "404");
}

@("webapps upgrade copies the artifact latest version")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.PATCH, "http://localhost/api/bashub/config/webapps/7001",
      `{"data":{"type":"webapps","attributes":{"version":"0.0.7"}}}`);
  assert(ex.status == 200);
  assert(parseJson(ex.body)["data"]["attributes"]["version"].get!string == "0.0.7");

  ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/config/webapps/upgrade", `{"ids":["7001"]}`);
  assert(ex.status == 200);
  assert(parseJson(ex.body)["success"].get!bool);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/webapps/7001");
  assert(parseJson(ex.body)["data"]["attributes"]["version"].get!string == "0.0.8");
}

@("host webapps only returns deployments targeting that host")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/hosts/2001/webapps?include=artifact");
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  assert(doc["data"].length == 1);
  assert(jsonText(doc["data"][0]["id"]) == "7001");
  assert(doc["data"][0]["attributes"]["gav"].get!string == "org.beangle.bashub:bas-web:war:0.0.8");
  bool hasArtifact;
  foreach (item; doc["included"]) {
    if (jsonText(item["type"]) == "artifacts" && jsonText(item["id"]) == "6001")
      hasArtifact = true;
  }
  assert(hasArtifact);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/hosts/9999/webapps");
  assert(ex.status == 404);
}

@("artifact webapps lists deployments using that artifact")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/artifacts/6001/webapps?include=artifact");
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  assert(doc["meta"]["page"]["total"].get!long == 1);
  assert(jsonText(doc["data"][0]["id"]) == "7001");
  assert(doc["data"][0]["attributes"]["gav"].get!string == "org.beangle.bashub:bas-web:war:0.0.8");
  bool hasArtifact;
  foreach (item; doc["included"]) {
    if (jsonText(item["type"]) == "artifacts" && jsonText(item["id"]) == "6001")
      hasArtifact = true;
  }
  assert(hasArtifact);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/artifacts/6002/webapps");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["meta"]["page"]["total"].get!long == 0);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/config/artifacts/9999/webapps");
  assert(ex.status == 404);
}

@("resource menus lists menus using that resource")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/resources/13002/menus?include=entry,resources");
  assert(ex.status == 200, ex.body);
  auto doc = parseJson(ex.body);
  assert(doc["meta"]["page"]["total"].get!long == 1);
  assert(jsonText(doc["data"][0]["id"]) == "14002");
  assert(doc["data"][0]["attributes"]["entryUrl"].get!string == "/setting/config.action");

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/resources/13001/menus");
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["meta"]["page"]["total"].get!long == 1);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/resources/9999/menus");
  assert(ex.status == 404);
}

@("reset-key needs a credential when auth is required")
unittest {
  auto ex = call(newRouter(true), HTTPMethod.POST,
      "http://localhost/api/bashub/config/projects/1001/reset-key");
  assert(ex.status == 401);
  assert(parseJson(ex.body)["errors"][0]["meta"]["redirectUrl"].get!string == "https://sas.openurp.net/cas");
}

@("menus export emits resources and nested menus as xml")
unittest {
  auto ex = call(newRouter(), HTTPMethod.GET, "http://localhost/api/bashub/ems/menus/export?app=11001");
  assert(ex.status == 200, ex.body);
  auto xml = parseJson(ex.body)["xml"].get!string;
  assert(xml.startsWith("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<project>"));
  assert(xml.canFind("<resource name=\"/setting/config.action\" title=\"配置管理\" scope=\"Protected\"/>"));
  assert(xml.canFind("<resource name=\"/setting/menu.action\" title=\"菜单管理\" scope=\"Private\"/>"));
  assert(xml.canFind("<menu indexno=\"1\" name=\"设置\" enName=\"setting\" params=\"\" fonticon=\"fa-cog\">"));
  assert(xml.canFind("<menu indexno=\"1.1\" name=\"配置管理\" enName=\"config\" " ~
      "entry=\"/setting/config.action\" params=\"\""));
  assert(xml.canFind("fonticon=\"fa-sliders\""));
  assert(xml.canFind("resources=\"/setting/menu.action\""));
  assert(xml.endsWith("</menu>\n</project>"));
}

@("menus import merges resources and nested menus, then exports them back")
unittest {
  auto router = newRouter();
  auto xml = `<?xml version="1.0" encoding="UTF-8"?>
<project>
  <resources>
    <resource name="/setting/new.action" title="新资源" scope="Public"/>
  </resources>
  <menu indexno="2" name="运维" enName="ops" fonticon="fa-tools">
    <children>
      <menu indexno="2.1" name="新资源" enName="new" entry="/setting/new.action"
            params="a=1&amp;b=2" resources="/setting/menu.action"/>
    </children>
  </menu>
</project>`;
  auto ex = upload(router, "http://localhost/api/bashub/ems/menus/import", multipartBody("11001", xml));
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["success"].get!bool);

  auto resources = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/resources/search?filter%5Bapp%5D=11001&page%5Bsize%5D=100").body)["data"];
  bool foundResource;
  foreach (ref item; resources) {
    auto attrs = item["attributes"];
    if (jsonText(attrs["name"]) == "/setting/new.action") {
      foundResource = true;
      assert(jsonText(attrs["title"]) == "新资源");
      assert(jsonText(attrs["scope"]) == "Public");
    }
  }
  assert(foundResource);

  auto menus = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/search?filter%5Bapp%5D=11001&page%5Bsize%5D=100").body)["data"];
  string rootId;
  string childId;
  foreach (ref item; menus) {
    if (jsonText(item["attributes"]["indexno"]) == "2")
      rootId = jsonText(item["id"]);
    if (jsonText(item["attributes"]["indexno"]) == "2.1")
      childId = jsonText(item["id"]);
  }
  assert(rootId.length > 0 && childId.length > 0);
  auto detail = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/" ~ childId ~ "?include=entry,resources").body);
  assert(jsonText(detail["data"]["relationships"]["parent"]["data"]["id"]) == rootId);
  assert(jsonText(detail["data"]["relationships"]["entry"]["data"]["id"]).length > 0);
  auto linked = detail["data"]["relationships"]["resources"]["data"].get!(Json[]);
  assert(linked.length == 2);

  ex = call(router, HTTPMethod.GET, "http://localhost/api/bashub/ems/menus/export?app=11001");
  assert(ex.status == 200, ex.body);
  auto exported = parseJson(ex.body)["xml"].get!string;
  assert(exported.canFind("<resource name=\"/setting/new.action\" title=\"新资源\"/>"));
  assert(exported.canFind("<menu indexno=\"2\" name=\"运维\" enName=\"ops\" fonticon=\"fa-tools\">"));
  assert(exported.canFind("params=\"a=1&amp;b=2\""));
  assert(exported.canFind("resources=\"/setting/menu.action\""));
}

@("menus import requires a file and an existing app")
unittest {
  auto router = newRouter();
  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/ems/menus/import");
  assert(ex.status == 400);

  ex = upload(router, "http://localhost/api/bashub/ems/menus/import", multipartBody("9999", "<project/>"));
  assert(ex.status == 404);
}

@("menu indexno is a position and entry is linked into resources")
unittest {
  auto router = newRouter();
  auto body = `{"data":{"type":"menus","attributes":{
    "name":"置顶","enName":"top","indexno":"1","params":""},
    "relationships":{
      "app":{"data":{"type":"apps","id":"11001"}},
      "parent":{"data":null},
      "entry":{"data":{"type":"resources","id":"13001"}}}}}`;
  auto ex = call(router, HTTPMethod.POST, "http://localhost/api/bashub/ems/menus", body);
  assert(ex.status == 201, ex.body);
  auto created = parseJson(ex.body)["data"];
  auto id = jsonText(created["id"]);
  assert(jsonText(created["attributes"]["indexno"]) == "1");

  auto detail = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/" ~ id ~ "?include=entry,resources").body);
  assert(jsonText(detail["data"]["relationships"]["entry"]["data"]["id"]) == "13001");
  bool entryLinked;
  foreach (ref item; detail["data"]["relationships"]["resources"]["data"]) {
    if (jsonText(item["id"]) == "13001")
      entryLinked = true;
  }
  assert(entryLinked);

  auto oldRoot = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/14001").body)["data"];
  assert(jsonText(oldRoot["attributes"]["indexno"]) == "2");
  auto oldChild = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/14002").body)["data"];
  assert(jsonText(oldChild["attributes"]["indexno"]) == "2.1");

  body = `{"data":{"type":"menus","attributes":{"indexno":"1"},
    "relationships":{"parent":{"data":{"type":"menus","id":"14001"}}}}}`;
  ex = call(router, HTTPMethod.PATCH, "http://localhost/api/bashub/ems/menus/" ~ id, body);
  assert(ex.status == 200, ex.body);
  auto moved = parseJson(ex.body)["data"];
  assert(jsonText(moved["attributes"]["indexno"]) == "2.1");

  oldChild = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/14002").body)["data"];
  assert(jsonText(oldChild["attributes"]["indexno"]) == "2.2");
}

@("disabling a menu disables its subtree")
unittest {
  auto router = newRouter();
  auto body = `{"data":{"type":"menus","attributes":{"enabled":false}}}`;
  auto ex = call(router, HTTPMethod.PATCH, "http://localhost/api/bashub/ems/menus/14001", body);
  assert(ex.status == 200, ex.body);
  auto child = parseJson(call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/ems/menus/14002").body)["data"];
  assert(child["attributes"]["enabled"].get!bool == false);
}

private bool isHex(string text) {
  foreach (c; text) {
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')))
      return false;
  }
  return true;
}

@("project endpoints resolve by project and internal ip")
unittest {
  auto router = newRouter();
  auto ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/endpoints?ip=10.0.0.20",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
  auto body = parseJson(ex.body);
  assert(body["ip"].get!string == "10.0.0.20");
  assert(body["endpoints"].get!(Json[]).length == 1);
  assert(body["endpoints"][0]["name"].get!string == "edge-web");
  assert(body["endpoints"][0]["engine"].get!string == "haproxy");

  ex = callWithHeaders(router, HTTPMethod.GET,
      "http://localhost/api/bashub/config/openurp.prod/endpoints?ip=10.0.0.99",
      ["Authorization": "Bearer fedcba9876543210fedcba9876543210"]);
  assert(ex.status == 200, ex.body);
  assert(parseJson(ex.body)["endpoints"].get!(Json[]).length == 0);
}

@("agents/status gives newly onboarded agents stable basReport arrays") unittest {
  auto agents = new AgentRegistry();
  auto router = newRouter(false, agents);
  agents.attach("shcmusic.yjs", "2001").host = "new-node";

  auto ex = call(router, HTTPMethod.GET,
      "http://localhost/api/bashub/monitor/agents/status?project=shcmusic.yjs");
  assert(ex.status == 200);
  auto item = parseJson(ex.body)["agents"].get!(Json[])[0];
  assert(item["basReport"]["instances"].type == Json.Type.array);
  assert(item["basReport"]["declared"].type == Json.Type.array);
  assert(item["health"].type == Json.Type.array);
}
