/* Copyright (C) 2026 Beangle
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

module bashub.route;
/// `/api/bashub/{ems,config,micdn,monitor}` 下的路由：hub 自己的端点在这里，
/// 通用 CRUD（`{resource}/search`、`{resource}/{id}`）交给 beangle.jsonapi 的 `JsonApiService`。
///
/// 资源名是路由参数，所以「支持哪些资源」只由 `hubRegistry()` 决定，路由不用跟着改。

import beangle.data.dao : DaoException;
import beangle.data.query : Query, QueryException, SortKey, parseQuery;
import beangle.jsonapi.document : attributeBool, attributeLong, attributeStrings, attributeText, errorDocument, okDocument, relationshipId, relationshipIds, unauthorizedDocument;
import beangle.data.resource : Registry, Resource;
import beangle.jsonapi.router : JsonApiService, RouteOptions, collectParams, requireAuth, withFormatSuffix,
  writeJsonApi;
import beangle.jsonapi.store : Store, StoreException;
import beangle.data.value : Row, jsonGet, jsonText, rowGet;
import beangle.commons.net.curl : curlGet;
import beangle.security.session : Session, SessionRepo, nowSeconds;

import bashub.artifactversion : refreshArtifactVersions;
import bashub.agent.channel : bearer;
import bashub.agent.registry : AgentRegistry, AgentSession, RequestOutcome;
import bashub.agent.socket : HealthSchedule, HeartbeatInterval, serveAgentSocket;
import bashub.api : ApiPrefixes, hubApiPrefixes, resourceApiGroup;
import bashub.config : HubConfig;
import bashub.menus : MenuXmlException, exportMenus, importMenus;
import bashub.project.menus : renderEmsMenus;
import bashub.project.certificate : certificateNotAfter;
import bashub.project.distribution : artifactGav;
import bashub.project.manifest : renderSetlineManifest, sha256Hex;
import bashub.project.micdnconfig : MicdnConfigException, MicdnConfigRecord, MicdnProjectView, MicdnState,
  composeMicdnConfig, createMicdnConfig, deleteMicdnConfig, ensureMicdnDownloadKey, loadMicdnConfig,
  loadMicdnProject, loadMicdnState, micdnProjectDocument, normalizeComponentSpec, plainComponent,
  readMicdnSettings, renderMicdnXml, saveMicdnConfig, saveMicdnSettings, validateComponentName,
  validateMountName;
import bashub.project.proxy : renderHaproxyMapForEndpoint, renderProxy, renderProxyForEndpoint;
import bashub.project.resolver : ProjectContext, dataOf, findProject, findProjectById, ipHeaderAddresses,
  loadAll, matchHostIp, resolveHostProject, resolveSetlineProject;
import bashub.project.script : renderHostScript;
import bashub.project.server : renderServerXml;
import bashub.security : HubSecurity;
import bashub.store : projectKey;

import core.time : seconds;
import std.datetime.systime : Clock;
import vibe.data.json : Json;
import vibe.core.core : sleep;
import vibe.core.path : toNativeString;
import vibe.core.log : logDebug, logError, logWarn;
import vibe.http.common : HTTPStatus;
import vibe.http.router : URLRouter;
import vibe.http.server : HTTPServerRequest, HTTPServerRequestHandler, HTTPServerResponse;
import beangle.security.web : SecurityContext;
import beangle.web.http : withWebAccess;

import std.algorithm : canFind, endsWith, sort;
import std.array : appender, join;
import std.base64 : Base64;
import std.conv : ConvException, to;
import std.file : read;
import std.functional : toDelegate;
import std.string : indexOf, lastIndexOf, replace, split, startsWith, strip, toLower;
import std.zip : ArchiveMember, CompressionMethod, ZipArchive;

/// `log/follow` 的轮询节拍与窗口。agent 侧仍是普通 `log:read`，SSE 只存在于 hub ↔ 浏览器之间。
private enum int LogFollowIntervalSeconds = 3;
private enum int LogFollowDefaultTail = 200;
private enum long LogFollowMaxTail = 2000;
/// 日志窗口可能要扫描较大的 console.out，给足读盘与传输时间。
private enum int LogReadTimeoutSeconds = 30;
/// service:* 可能包含一次 stop（默认等 15s）再加启动与依赖解析，给足两分钟。
private enum int ServiceTimeoutSeconds = 120;
/// 来自 agent 的日志窗口上限；不能信任对端会遵守 basctl 侧的限制。
private enum long MaxAgentLogLines = 2000;
private enum size_t MaxAgentLogLineBytes = 4096;
private enum size_t MaxAgentLogBytes = 256 * 1024;
/// 能力查询一次最多问几项；前端只问当前页面上的动作，不需要枚举整个授权域。
private enum size_t MaxAuthorizationChecks = 20;

/// `log:read` 的解包结果；只保留跟随需要的那几个字段。
private struct AgentLogWindow {
  long total;
  long from;
  long to;
  string[] lines;
}

/// `result.data = {total, from, to, lines}`；字段缺失或类型不对就当作坏的 agent 应答。
private bool decodeLogWindow(Json data, out AgentLogWindow window) {
  if (data.type != Json.Type.object)
    return false;
  auto total = data["total"];
  auto from = data["from"];
  auto to = data["to"];
  auto lines = data["lines"];
  if (total.type != Json.Type.int_ || from.type != Json.Type.int_ || to.type != Json.Type.int_
      || lines.type != Json.Type.array)
    return false;

  AgentLogWindow parsed;
  parsed.total = total.get!long;
  parsed.from = from.get!long;
  parsed.to = to.get!long;
  if (parsed.total < 0 || parsed.from < 0 || parsed.to < 0)
    return false;
  if (lines.length > MaxAgentLogLines)
    return false;
  size_t usedBytes;
  foreach (ref item; lines) {
    if (item.type != Json.Type.string)
      return false;
    auto line = item.get!string;
    if (line.length > MaxAgentLogLineBytes)
      return false;
    usedBytes += line.length + 1;
    if (usedBytes > MaxAgentLogBytes)
      return false;
    parsed.lines ~= line;
  }
  window = parsed;
  return true;
}

/// SSE 事件负载；`reset=true` 让客户端替换旧窗口（首次取尾部或日志轮转）。
private Json logPayload(AgentLogWindow window, bool reset) {
  Json[] lines;
  foreach (line; window.lines)
    lines ~= Json(line);
  auto doc = Json.emptyObject;
  doc["total"] = Json(window.total);
  doc["from"] = Json(window.from);
  doc["to"] = Json(window.to);
  doc["lines"] = Json(lines);
  doc["reset"] = Json(reset);
  return doc;
}

/// 写一条 SSE 事件并立刻 flush；模板参数是为了接住 `bodyWriter` 的 `InterfaceProxy`。
private void writeSseEvent(T)(T sink, string event, Json data, long id, bool withId = true) {
  if (withId)
    sink.write("id: " ~ id.to!string ~ "\n");
  sink.write("event: " ~ event ~ "\n");
  sink.write("data: " ~ data.toString ~ "\n\n");
  sink.flush();
}

/// SSE 注释行：浏览器会忽略内容，只用来保活。
private void writeSseComment(T)(T sink, string text) {
  sink.write(": " ~ text ~ "\n\n");
  sink.flush();
}

/// 流内错误：不用 `event: error`，避免和 EventSource 自己的连接错误事件同名。
private void writeSseFailure(T)(T sink, string outcome, string error) {
  auto doc = Json.emptyObject;
  doc["outcome"] = Json(outcome);
  doc["error"] = Json(error);
  writeSseEvent(sink, "failure", doc, 0, false);
}

/** bas hub 自己的端点（不落在通用 CRUD 上的那几个）。 */
class HubService {
  private HubConfig cfg;
  private Registry reg;
  private Store store;
  private RouteOptions opts;
  private ApiPrefixes api;
  private SessionRepo sessions;
  private AgentRegistry agents;
  private HubSecurity security;

  this(HubConfig cfg, Registry reg, Store store, in RouteOptions opts, in ApiPrefixes api,
      SessionRepo sessions = null, AgentRegistry agents = null, HubSecurity security = null) {
    this.cfg = cfg;
    this.reg = reg;
    this.store = store;
    this.opts = opts;
    this.api = api;
    this.sessions = sessions;
    this.agents = agents is null ? new AgentRegistry() : agents;
    this.security = security;
  }

  /// `GET /api/bashub/ems/configs`：登录前就要可读，前端据此知道 ems 地址与 CAS 前缀。
  void configs(HTTPServerRequest req, HTTPServerResponse res) {
    auto doc = Json.emptyObject;
    doc["ems_base"] = Json(cfg.emsBase);
    doc["app_name"] = Json(cfg.appName);
    doc["logoUrl"] = Json(cfg.emsBase ~ "/api/platform/config/domains/logo");
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/config/{project}/server`：basctl 拉取的 server.xml。
  ///
  /// 机器端点不属于 JSON:API，也不走浏览器登录；Project 名定位记录，`Authorization:
  /// Bearer <project>:<Project.key>` 证明这台机器有权取走配置。不再接受可伪造的 `ip:` 头。
  void projectServer(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }
    try {
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(renderServerXml(store, reg, project, false),
          HTTPStatus.ok, "application/xml");
    } catch (Exception e) {
      logError("Render server.xml failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/config/projects/{id}/server`：管理台查看最终 server.xml。
  ///
  /// 与机器下载端点分开：这里按登录会话鉴权，不要求 Project key，也不接受 `ip:` 头。
  void projectServerView(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ req.params.get("id", "")),
          HTTPStatus.notFound);
      return;
    }
    try {
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(renderServerXml(store, reg, project, true),
          HTTPStatus.ok, "application/xml");
    } catch (Exception e) {
      logError("Render server.xml failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/config/{project}/endpoints?ip=...`：按 project+IP 查询 endpoint。
  void projectEndpoints(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }
    auto ip = req.query.get("ip", "").strip;
    if (ip.length == 0) {
      writeJsonApi(res, errorDocument(400, "缺少 IP", "ip is required", "ip"), HTTPStatus.badRequest);
      return;
    }
    auto endpoints = dataOf(store.search(reg.find("endpoints"), projectEndpointQuery(project.id)));
    Json[] result;
    foreach (endpoint; endpoints)
      if (endpointContainsIp(endpoint, ip))
        result ~= endpointJson(endpoint);
    auto doc = Json.emptyObject;
    doc["ip"] = Json(ip);
    doc["endpoints"] = Json(result);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// 选取请求对应的 agent；query `ip` 优先，其次 `ip` 请求头，最后只接受唯一会话。
  private AgentSession chooseAgent(HTTPServerRequest req, string projectName) {
    if (agents is null)
      return null;
    auto requested = ipHeaderAddresses(req.query.get("ip", ""));
    if (requested.length == 0)
      requested = ipHeaderAddresses(req.headers.get("ip", ""));
    auto sessions = agents.sessionsOf(projectName);
    if (requested.length > 0) {
      foreach (session; sessions)
        if (requested.canFind(session.ip))
          return session;
      return null;
    }
    return sessions.length == 1 ? sessions[0] : null;
  }

  /// 找到包含该 agent IP 的 endpoint；找不到返回 undefined。
  private Json endpointForIp(ProjectContext project, string ip) {
    if (ip.length == 0)
      return Json(null);
    foreach (endpoint; dataOf(store.search(reg.find("endpoints"), projectEndpointQuery(project.id))))
      if (endpointContainsIp(endpoint, ip))
        return endpoint;
    return Json(null);
  }

  /// 由 basagent 上报的实例生成 routes 文档；host 取 endpoint 域名，无域名用 *。
  private Json routeDocument(ProjectContext project, AgentSession chosen) {
    if (chosen is null || chosen.basReport.type != Json.Type.object)
      return Json(null);
    auto endpoint = endpointForIp(project, chosen.ip);
    auto host = endpoint.type == Json.Type.object ? attributeText(endpoint, "domain").strip : "";
    if (host.length == 0)
      host = "*";
    auto report = chosen.basReport;
    auto instances = jsonGet(report, "instances");
    long[string] ports;
    if (instances.type == Json.Type.array) {
      foreach (ref instance; instances) {
        auto portValue = jsonGet(instance, "httpPort");
        if (portValue.type != Json.Type.int_)
          continue;
        auto port = portValue.get!long;
        if (port <= 0 || port > 65535)
          continue;
        auto webapps = jsonGet(instance, "webapps");
        if (webapps.type != Json.Type.array)
          continue;
        foreach (ref webapp; webapps) {
          auto context = jsonText(jsonGet(webapp, "context")).strip;
          if (context.length > 0)
            addRoute(ports, context, port);
          auto urls = jsonGet(webapp, "urls");
          if (urls.type == Json.Type.array)
            foreach (ref url; urls)
              addRoute(ports, jsonText(url), port);
        }
      }
    }

    string[] prefixes = ports.keys;
    prefixes.sort!((a, b) => a.length == b.length ? a < b : a.length > b.length);
    Json[] routes;
    foreach (prefix; prefixes) {
      auto item = Json.emptyObject;
      item["prefix"] = Json(prefix);
      item["port"] = Json(ports[prefix]);
      routes ~= item;
    }
    auto doc = Json.emptyObject;
    doc["host"] = Json(host);
    doc["ip"] = Json(chosen.ip);
    doc["routes"] = Json(routes);
    return doc;
  }

  /// `GET /api/bashub/config/{project}/routes?ip=...`：当前 agent 的运行路由。
  void projectRoutes(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }

    auto chosen = chooseAgent(req, projectName);
    if (chosen is null) {
      writeJsonApi(res, errorDocument(404, "节点不在线", "no matching agent for " ~ projectName),
          HTTPStatus.notFound);
      return;
    }
    auto doc = routeDocument(project, chosen);
    if (doc.type != Json.Type.object) {
      writeJsonApi(res, errorDocument(404, "节点未上报", "agent has not reported instances"),
          HTTPStatus.notFound);
      return;
    }
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  private static void addRoute(ref long[string] ports, string rawPrefix, long port) {
    auto prefix = rawPrefix.strip;
    if (prefix.length == 0)
      return;
    if (prefix[0] != '/')
      prefix = "/" ~ prefix;
    while (prefix.length > 1 && prefix[$ - 1] == '/')
      prefix = prefix[0 .. $ - 1];
    if (prefix.startsWith("/_setline"))
      return;
    if (prefix !in ports)
      ports[prefix] = port;
  }

  /// `GET /api/bashub/config/{project}/endpoints/{name}/certificate`：endpoint 公钥证书。
  void projectEndpointCertificate(HTTPServerRequest req, HTTPServerResponse res) {
    writeEndpointCertificate(req, res, false);
  }

  /// `GET /api/bashub/config/{project}/endpoints/{name}/certificate-key`：endpoint 私钥。
  void projectEndpointCertificateKey(HTTPServerRequest req, HTTPServerResponse res) {
    writeEndpointCertificate(req, res, true);
  }

  private void writeEndpointCertificate(HTTPServerRequest req, HTTPServerResponse res, bool privateKey) {
    auto projectName = req.params.get("project", "");
    auto endpointName = req.params.get("name", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }
    Json endpoints;
    auto query = projectEndpointQuery(project.id);
    foreach (endpoint; dataOf(store.search(reg.find("endpoints"), query))) {
      if (attributeText(endpoint, "name") == endpointName) {
        endpoints = endpoint;
        break;
      }
    }
    if (endpoints.type == Json.Type.undefined) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    auto id = jsonText(endpoints["id"]);
    string text;
    if (privateKey)
      text = jsonText(store.fetchColumn(reg.find("endpoints"), id, "private_key"));
    else {
      Row row;
      if (store.fetchRaw(reg.find("endpoints"), id, row))
        text = jsonText(rowGet(row, "certificate"));
    }
    res.headers["Cache-Control"] = "no-store";
    res.writeBody(text, HTTPStatus.ok, "application/x-pem-file");
  }

  private Query projectEndpointQuery(string projectId) {
    Query query;
    query.addFilter("project", projectId);
    return query;
  }

  private bool endpointContainsIp(Json endpoint, string ip) {
    foreach (part; attributeText(endpoint, "ips").split(","))
      if (part.strip == ip)
        return true;
    return false;
  }

  private Json endpointJson(Json endpoint) {
    auto item = Json.emptyObject;
    item["name"] = Json(attributeText(endpoint, "name"));
    item["ips"] = Json(attributeText(endpoint, "ips"));
    item["domain"] = Json(attributeText(endpoint, "domain"));
    item["engine"] = Json(attributeText(endpoint, "engine"));
    item["forceHttps"] = Json(attributeBool(endpoint, "forceHttps"));
    item["httpPort"] = Json(attributeLong(endpoint, "httpPort"));
    item["httpsPort"] = Json(attributeLong(endpoint, "httpsPort"));
    item["enableHttps"] = Json(attributeBool(endpoint, "enableHttps"));
    item["maxconn"] = Json(attributeLong(endpoint, "maxconn"));
    item["sslCiphers"] = Json(attributeText(endpoint, "sslCiphers"));
    item["sslProtocols"] = Json(attributeText(endpoint, "sslProtocols"));
    return item;
  }

  /// `GET /api/bashub/config/{project}/proxy`：按 endpoint 输出 haproxy 配置。
  /// 机器下载与 `config/server` 使用同一个 Project key；不存在的 Project 返回 404。
  /// 未指定 endpoint 时选 default，否则第一个；兼容旧的项目级代理预览。
  private string defaultEndpointName(ProjectContext project) {
    auto endpoints = dataOf(store.search(reg.find("endpoints"), projectEndpointQuery(project.id)));
    string fallback;
    foreach (endpoint; endpoints) {
      auto current = attributeText(endpoint, "name");
      if (fallback.length == 0)
        fallback = current;
      if (current == "default")
        return current;
    }
    // 没有 default 时优先选实际被 webapp 引用的 endpoint，避免预览到空代理。
    bool[string] used;
    foreach (webapp; dataOf(store.search(reg.find("webapps"), projectEndpointQuery(project.id))))
      foreach (id; relationshipIds(webapp, "endpoints"))
        used[id] = true;
    foreach (endpoint; endpoints)
      if (jsonText(endpoint["id"]) in used)
        return attributeText(endpoint, "name");
    return fallback;
  }

  void projectEndpointProxy(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }
    try {
      auto endpointName = req.params.get("endpoint", "");
      if (endpointName.length == 0)
        endpointName = defaultEndpointName(project);
      if (endpointName.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      Json endpoint;
      if (!findEndpointJson(project, endpointName, endpoint)) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      auto engine = attributeText(endpoint, "engine").strip;
      if (engine.length && engine != "haproxy") {
        res.writeBody("endpoint " ~ endpointName ~ " uses " ~ engine ~ "; change it to haproxy",
            HTTPStatus.badRequest);
        return;
      }
      auto text = renderProxyForEndpoint(store, reg, project, endpointName);
      if (text.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      res.writeBody(text, HTTPStatus.ok, "text/plain");
    } catch (Exception e) {
      logError("Render endpoint proxy config failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/config/{project}/proxy-bundle?engine=haproxy`：
  /// 下载可直接安装的代理配置与证书，basctl proxy 只负责校验和落盘。
  void projectProxyBundle(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      writeJsonApi(res, errorDocument(404, "项目不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }
    auto engine = req.query.get("engine", "").strip;
    if (engine.length == 0)
      engine = "haproxy";
    if (engine != "haproxy") {
      writeJsonApi(res, errorDocument(400, "引擎非法", "engine must be haproxy", "engine"),
          HTTPStatus.badRequest);
      return;
    }
    auto endpointName = req.query.get("endpoint", "").strip;
    if (endpointName.length == 0)
      endpointName = defaultEndpointName(project);
    if (endpointName.length == 0) {
      writeJsonApi(res, errorDocument(404, "代理点不存在", "no endpoint"), HTTPStatus.notFound);
      return;
    }
    Json endpoint;
    if (!findEndpointJson(project, endpointName, endpoint)) {
      writeJsonApi(res, errorDocument(404, "代理点不存在", endpointName), HTTPStatus.notFound);
      return;
    }
    auto endpointEngine = attributeText(endpoint, "engine").strip;
    if (endpointEngine.length == 0)
      endpointEngine = "haproxy";
    if (endpointEngine != "haproxy") {
      writeJsonApi(res, errorDocument(400, "引擎不受支持",
          "endpoint " ~ endpointName ~ " uses " ~ endpointEngine ~ "; change it to haproxy", "engine"),
          HTTPStatus.badRequest);
      return;
    }
    auto certDir = req.query.get("cert-dir", "").strip;
    auto routeMap = req.query.get("route-map", "").strip;
    try {
      auto bytes = createProxyBundle(project, engine, endpointName, certDir, routeMap);
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(bytes, HTTPStatus.ok, "application/zip");
    } catch (Exception e) {
      logError("Render proxy bundle failed: %s", e.msg);
      writeJsonApi(res, errorDocument(500, "代理配置生成失败", e.msg), HTTPStatus.internalServerError);
    }
  }

  private static struct ProxyBundleParts {
    string configPath;
    string config;
    string certificate;
    string privateKey;
    string routeMapFile;
    string routeMap;
  }

  private ProxyBundleParts proxyBundleParts(ProjectContext project, string engine, string endpointName,
      string certDir = "", string routeMapPath = "") {
    Json endpoint;
    if (!findEndpointJson(project, endpointName, endpoint))
      throw new Exception("endpoint not found: " ~ endpointName);
    ProxyBundleParts parts;
    parts.config = renderProxyForEndpoint(store, reg, project, endpointName, certDir, routeMapPath);
    if (parts.config.length == 0)
      throw new Exception("empty proxy config");
    Row row;
    auto endpoints = reg.find("endpoints");
    if (store.fetchRaw(endpoints, jsonText(endpoint["id"]), row))
      parts.certificate = jsonText(rowGet(row, "certificate"));
    parts.privateKey = jsonText(store.fetchColumn(endpoints, jsonText(endpoint["id"]), "private_key"));
    parts.configPath = "config/haproxy.cfg";
    parts.routeMapFile = "config/bas-routes.map";
    parts.routeMap = renderHaproxyMapForEndpoint(store, reg, project, endpointName, routeMapPath);
    return parts;
  }

  /// 与 bundle 里的 manifest.json 完全同源，对 manifest 取 sha256 就是稳定的 configHash。
  private static string proxyManifest(const ProxyBundleParts parts, string engine, string endpointName) {
    return "{\n  \"schema\": 1,\n  \"engine\": \"" ~ engine ~ "\",\n"
        ~ "  \"endpoint\": \"" ~ endpointName ~ "\",\n  \"files\": {\n"
        ~ "    \"config\": {\"path\": \"" ~ parts.configPath ~ "\", \"sha256\": \"" ~ sha256Hex(parts.config) ~ "\"},\n"
        ~ "    \"certificate\": {\"path\": \"certificate/cert.pem\", \"sha256\": \"" ~ sha256Hex(parts.certificate) ~ "\"},\n"
        ~ "    \"privateKey\": {\"path\": \"certificate/key.pem\", \"sha256\": \"" ~ sha256Hex(parts.privateKey) ~ "\"}"
        ~ ",\n    \"routeMap\": {\"path\": \"" ~ parts.routeMapFile ~ "\", \"sha256\": \"" ~ sha256Hex(parts.routeMap) ~ "\"}"
        ~ "\n  }\n}\n";
  }

  private ubyte[] createProxyBundle(ProjectContext project, string engine, string endpointName,
      string certDir = "", string routeMapPath = "") {
    auto parts = proxyBundleParts(project, engine, endpointName, certDir, routeMapPath);
    auto manifest = proxyManifest(parts, engine, endpointName);
    auto zip = new ZipArchive();
    addZip(zip, "manifest.json", manifest);
    addZip(zip, parts.configPath, parts.config);
    addZip(zip, "certificate/cert.pem", parts.certificate);
    addZip(zip, "certificate/key.pem", parts.privateKey);
    addZip(zip, parts.routeMapFile, parts.routeMap);
    return cast(ubyte[]) zip.build().dup;
  }

  /// 当前配置的 bundle hash；和 endpoint 里记录的「最近一次应用」对比即可判断是否待应用。
  private string proxyBundleHash(ProjectContext project, string engine, string endpointName) {
    return sha256Hex(proxyManifest(proxyBundleParts(project, engine, endpointName), engine, endpointName));
  }

  private void addZip(ZipArchive zip, string name, string content) {
    auto member = new ArchiveMember();
    member.name = name;
    member.compressionMethod = CompressionMethod.deflate;
    member.expandedData = cast(ubyte[]) content.dup;
    zip.addMember(member);
  }

  void projectProxy(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }
    try {
      auto endpoint = req.query.get("endpoint", "");
      if (endpoint.length == 0)
        endpoint = defaultEndpointName(project);
      if (endpoint.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      auto text = renderProxyForEndpoint(store, reg, project, endpoint);
      if (text.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      res.writeBody(text, HTTPStatus.ok, "text/plain");
    } catch (Exception e) {
      logError("Render proxy config failed: %s", e.toString);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/config/projects/{id}/endpoints/{name}/certificate`：管理台读取 endpoint 证书。
  void projectEndpointCertificateInfo(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    Json endpoint;
    if (!findEndpointJson(project, req.params.get("name", ""), endpoint)) {
      writeJsonApi(res, errorDocument(404, "代理点不存在", "endpoint not found"), HTTPStatus.notFound);
      return;
    }
    Row row;
    auto doc = Json.emptyObject;
    doc["certificate"] = Json("");
    doc["keySet"] = Json(false);
    auto endpoints = reg.find("endpoints");
    if (store.fetchRaw(endpoints, jsonText(endpoint["id"]), row))
      doc["certificate"] = Json(jsonText(rowGet(row, "certificate")));
    // 只回列里的值：解析发生在保存时（`updateProjectEndpointCertificate`），读取一律读原数据。
    doc["certificateNotAfter"] = Json(jsonText(rowGet(row, "certificate_not_after")));
    doc["keySet"] = Json(jsonText(store.fetchColumn(endpoints, jsonText(endpoint["id"]), "private_key")).length > 0);
    res.headers["Cache-Control"] = "no-store";
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `PATCH /api/bashub/config/projects/{id}/endpoints/{name}/certificate`：保存 endpoint 证书；私钥留空保持原值。
  void updateProjectEndpointCertificate(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    Json endpoint;
    if (!findEndpointJson(project, req.params.get("name", ""), endpoint)) {
      writeJsonApi(res, errorDocument(404, "代理点不存在", "endpoint not found"), HTTPStatus.notFound);
      return;
    }
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    auto certificate = normalizePem(jsonText(jsonGet(body, "certificate")));
    if (certificate.length == 0 || !certificate.canFind("-----BEGIN CERTIFICATE-----")) {
      writeJsonApi(res, errorDocument(400, "证书格式非法", "certificate must be PEM with BEGIN CERTIFICATE",
          "certificate"), HTTPStatus.badRequest);
      return;
    }
    auto privateKey = normalizePem(jsonText(jsonGet(body, "privateKey")));
    if (privateKey.length > 0 && !privateKey.canFind("PRIVATE KEY-----")) {
      writeJsonApi(res, errorDocument(400, "私钥格式非法", "privateKey must be PEM with PRIVATE KEY", "privateKey"),
          HTTPStatus.badRequest);
      return;
    }
    auto manualExpiry = jsonText(jsonGet(body, "certificateNotAfter")).strip;
    auto detectedExpiry = certificateNotAfter(certificate);
    auto expires = detectedExpiry.length > 0 ? detectedExpiry : manualExpiry;
    Row values;
    values["certificate"] = Json(certificate);
    values["certificate_not_after"] = Json(expires);
    if (privateKey.length > 0)
      values["private_key"] = Json(privateKey);
    auto endpoints = reg.find("endpoints");
    auto endpointId = jsonText(endpoint["id"]);
    store.updateColumns(endpoints, endpointId, values);
    auto doc = Json.emptyObject;
    doc["certificate"] = Json(certificate);
    doc["certificateNotAfter"] = Json(expires);
    doc["keySet"] = Json(jsonText(store.fetchColumn(endpoints, endpointId, "private_key")).length > 0);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  private bool findEndpointJson(ProjectContext project, string name, out Json endpoint) {
    foreach (item; dataOf(store.search(reg.find("endpoints"), projectEndpointQuery(project.id)))) {
      if (attributeText(item, "name") == name) {
        endpoint = item;
        return true;
      }
    }
    return false;
  }

  /// PEM 只保留一份稳定的换行。
  private static string normalizePem(string value) {
    auto text = value.replace("\r\n", "\n").replace("\r", "\n").strip;
    return text.length > 0 && !text.endsWith("\n") ? text ~ "\n" : text;
  }

  /// `GET /api/bashub/config/{project}/setline-manifest`：一次请求返回 setline 所需全部资源的 SHA-256。
  /// agent 先比清单，只下载变化项；值与对应下载端点的响应 Body 完全一致。
  void projectManifest(HTTPServerRequest req, HTTPServerResponse res) {
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    if (!projectTokenAccepted(req, projectName, attributeText(project.data, "key"))) {
      writeConfigUnauthorized(res);
      return;
    }

    auto endpointName = req.query.get("endpoint", "");
    Json endpoint;
    if (endpointName.length == 0) {
      auto items = dataOf(store.search(reg.find("endpoints"), projectEndpointQuery(project.id)));
      if (items.length > 0) {
        endpointName = attributeText(items[0], "name");
        foreach (item; items)
          if (attributeText(item, "name") == "default")
            endpointName = "default";
      }
    }
    if (endpointName.length > 0 && !findEndpointJson(project, endpointName, endpoint)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    Row row;
    auto certificate = "";
    auto certificateKey = "";
    if (endpoint.type == Json.Type.object
        && store.fetchRaw(reg.find("endpoints"), jsonText(endpoint["id"]), row))
      certificate = jsonText(rowGet(row, "certificate"));
    if (endpoint.type == Json.Type.object)
      certificateKey = jsonText(store.fetchColumn(reg.find("endpoints"), jsonText(endpoint["id"]), "private_key"));
    try {
      auto proxy = endpoint.type == Json.Type.object
          ? renderProxyForEndpoint(store, reg, project, endpointName)
          : renderProxy(store, reg, project);
      auto text = renderSetlineManifest(proxy, certificate, certificateKey);
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(text, HTTPStatus.ok, "application/json");
    } catch (Exception e) {
      logError("Render setline manifest failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `POST /api/bashub/config/projects/{id}/proxy/apply`：让代理节点的 agent 应用 bundle。
  ///
  /// 管理台只发 engine/endpoint；目标 IP 取 endpoint 的 `ips`，agent 自己下载、校验，
  /// 再触发本机受 polkit 限制的 root helper。返回逐 IP 结果，失败不影响其他节点。
  void applyProjectProxy(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    auto engine = jsonText(jsonGet(body, "engine")).strip;
    auto endpointName = jsonText(jsonGet(body, "endpoint")).strip;
    if (endpointName.length == 0)
      endpointName = defaultEndpointName(project);
    Json endpoint;
    if (endpointName.length == 0 || !findEndpointJson(project, endpointName, endpoint)) {
      writeJsonApi(res, errorDocument(404, "代理点不存在", endpointName), HTTPStatus.notFound);
      return;
    }
    auto endpointEngine = attributeText(endpoint, "engine").strip;
    if (endpointEngine.length == 0)
      endpointEngine = "haproxy";
    if (endpointEngine != "haproxy") {
      writeJsonApi(res, errorDocument(400, "引擎不受支持",
          "endpoint " ~ endpointName ~ " uses " ~ endpointEngine ~ "; change it to haproxy", "engine"),
          HTTPStatus.badRequest);
      return;
    }
    if (engine.length == 0)
      engine = endpointEngine;
    if (engine != "haproxy") {
      writeJsonApi(res, errorDocument(400, "引擎非法", "engine must be haproxy", "engine"),
          HTTPStatus.badRequest);
      return;
    }

    string[] ips;
    foreach (part; attributeText(endpoint, "ips").split(",")) {
      auto ip = part.strip;
      if (ip.length > 0 && !ips.canFind(ip))
        ips ~= ip;
    }
    if (ips.length == 0) {
      writeJsonApi(res, errorDocument(400, "代理点没有节点", "endpoint.ips is empty", "ips"),
          HTTPStatus.badRequest);
      return;
    }

    // 与 agent 会话登记、监控和 reload 使用同一个 Project 身份。
    auto projectName = attributeText(project.data, "qualifiedName").strip;
    if (projectName.length == 0) {
      writeJsonApi(res, errorDocument(500, "Project 缺少 qualifiedName",
          "project.qualifiedName is empty"), HTTPStatus.internalServerError);
      return;
    }
    // 应用前先算当前 bundle 的 hash；成功后按 IP 记录，供「已应用/待应用」对比。
    string bundleHash;
    try
      bundleHash = proxyBundleHash(project, engine, endpointName);
    catch (Exception e) {
      writeJsonApi(res, errorDocument(500, "代理配置生成失败", e.msg), HTTPStatus.internalServerError);
      return;
    }

    Json[] entries;
    foreach (ip; ips) {
      auto reply = agents.proxyApply(projectName, ip, engine, endpointName);
      Json entry = ["host": Json(ip), "ok": Json(reply.outcome == RequestOutcome.ok)];
      if (reply.data.type == Json.Type.object)
        entry["data"] = reply.data;
      if (reply.error.length > 0)
        entry["error"] = Json(reply.error);
      entries ~= entry;
    }
    bool anyApplied;
    foreach (ref entry; entries)
      if (jsonText(jsonGet(entry, "ok")) == "true")
        anyApplied = true;
    if (anyApplied) {
      try {
        auto endpointsRes = reg.find("endpoints");
        auto endpointId = jsonText(endpoint["id"]);
        Json applied = Json.emptyObject;
        Row raw;
        if (store.fetchRaw(endpointsRes, endpointId, raw)) {
          auto current = rowGet(raw, "proxy_applied");
          if (current.type == Json.Type.object)
            applied = current;
        }
        auto appliedAt = Clock.currTime.toISOExtString;
        foreach (ref entry; entries) {
          if (jsonText(jsonGet(entry, "ok")) != "true")
            continue;
          Json record = Json.emptyObject;
          record["hash"] = Json(bundleHash);
          record["at"] = Json(appliedAt);
          applied[jsonText(entry["host"])] = record;
        }
        Row values;
        values["proxy_applied"] = applied;
        store.updateColumns(endpointsRes, endpointId, values);
      } catch (Exception e) {
        logWarn("Record proxy applied hash failed: %s", e.msg);
      }
    }
    Json doc = Json.emptyObject;
    doc["data"] = Json(entries);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/config/projects/{id}/proxy-state`：逐 endpoint/IP 对比当前 bundle hash 与最近应用记录。
  void projectProxyState(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    auto endpointsRes = reg.find("endpoints");
    Json[] items;
    foreach (endpoint; dataOf(store.search(endpointsRes, projectEndpointQuery(project.id)))) {
      auto name = attributeText(endpoint, "name");
      auto engine = attributeText(endpoint, "engine").strip;
      if (engine.length == 0)
        engine = "haproxy";
      string hash;
      try
        hash = proxyBundleHash(project, engine, name);
      catch (Exception e)
        logWarn("Render proxy hash for state failed: %s", e.msg);
      Json applied = Json.emptyObject;
      Row raw;
      if (store.fetchRaw(endpointsRes, jsonText(endpoint["id"]), raw)) {
        auto value = rowGet(raw, "proxy_applied");
        if (value.type == Json.Type.object)
          applied = value;
      }
      Json[] nodes;
      foreach (part; attributeText(endpoint, "ips").split(",")) {
        auto ip = part.strip;
        if (ip.length == 0)
          continue;
        Json node = Json.emptyObject;
        node["ip"] = Json(ip);
        if (hash.length == 0) {
          node["state"] = Json("error");
        } else {
          auto stored = jsonGet(applied, ip);
          if (stored.type == Json.Type.object) {
            auto storedHash = jsonText(jsonGet(stored, "hash"));
            node["state"] = Json(storedHash == hash ? "applied" : "pending");
            node["appliedHash"] = Json(storedHash);
            node["appliedAt"] = Json(jsonText(jsonGet(stored, "at")));
          } else {
            node["state"] = Json("unknown");
          }
        }
        nodes ~= node;
      }
      Json item = Json.emptyObject;
      item["name"] = Json(name);
      item["engine"] = Json(engine);
      item["hash"] = Json(hash);
      item["nodes"] = Json(nodes);
      items ~= item;
    }
    Json doc = Json.emptyObject;
    doc["data"] = Json(items);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/config/projects/{id}/proxy-bundle`：管理台直接下载 ZIP bundle。
  /// 只按登录会话鉴权，不要求 Project key。
  void projectProxyBundleView(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    auto engine = req.query.get("engine", "").strip;
    if (engine.length == 0)
      engine = "haproxy";
    if (engine != "haproxy") {
      writeJsonApi(res, errorDocument(400, "引擎非法", "engine must be haproxy", "engine"),
          HTTPStatus.badRequest);
      return;
    }
    auto endpointName = req.query.get("endpoint", "").strip;
    if (endpointName.length == 0)
      endpointName = defaultEndpointName(project);
    Json endpoint;
    if (endpointName.length == 0 || !findEndpointJson(project, endpointName, endpoint)) {
      writeJsonApi(res, errorDocument(404, "代理点不存在", "endpoint not found"), HTTPStatus.notFound);
      return;
    }
    auto endpointEngine = attributeText(endpoint, "engine").strip;
    if (endpointEngine.length == 0)
      endpointEngine = "haproxy";
    if (endpointEngine != "haproxy") {
      writeJsonApi(res, errorDocument(400, "引擎不受支持",
          "endpoint " ~ endpointName ~ " uses " ~ endpointEngine ~ "; change it to haproxy", "engine"),
          HTTPStatus.badRequest);
      return;
    }
    auto certDir = req.query.get("cert-dir", "").strip;
    auto routeMap = req.query.get("route-map", "").strip;
    try {
      auto bytes = createProxyBundle(project, engine, endpointName, certDir, routeMap);
      res.headers["Cache-Control"] = "no-store";
      res.headers["Content-Disposition"] = "attachment; filename=\"proxy-bundle-" ~ engine ~ ".zip\"";
      res.writeBody(bytes, HTTPStatus.ok, "application/zip");
    } catch (Exception e) {
      logError("Render proxy bundle for console failed: %s", e.msg);
      writeJsonApi(res, errorDocument(500, "代理配置生成失败", e.msg), HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/config/projects/{id}/proxy`：管理台查看最终代理配置。
  /// `GET /api/bashub/config/projects/{id}/proxy-map`：管理台查看 HAProxy 路由 map。
  void projectProxyMapView(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found"), HTTPStatus.notFound);
      return;
    }
    try {
      auto endpoint = req.query.get("endpoint", "").strip;
      if (endpoint.length == 0)
        endpoint = defaultEndpointName(project);
      if (endpoint.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      auto text = renderHaproxyMapForEndpoint(store, reg, project, endpoint);
      if (text.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(text, HTTPStatus.ok, "text/plain");
    } catch (Exception e) {
      logError("Render proxy map failed: %s", e.toString);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  void projectProxyView(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    ProjectContext project;
    if (!findProjectById(reg, store, req.params.get("id", ""), project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ req.params.get("id", "")),
          HTTPStatus.notFound);
      return;
    }
    try {
      auto endpoint = req.query.get("endpoint", "");
      if (endpoint.length == 0)
        endpoint = defaultEndpointName(project);
      if (endpoint.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      auto text = renderProxyForEndpoint(store, reg, project, endpoint);
      if (text.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(text, HTTPStatus.ok, "text/plain");
    } catch (Exception e) {
      logError("Render proxy config failed: %s", e.toString);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }


  /// `GET /api/bashub/ems/{project}/menus/{appName}`：当前 Project 部署应用的资源与菜单 XML。
  void projectEmsMenus(HTTPServerRequest req, HTTPServerResponse res) {
    ProjectContext project;
    string matched;
    if (!resolveHostProject(reg, store, req.params.get("project", ""), req.headers.get("ip", ""),
        project, matched)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    try {
      auto text = renderEmsMenus(store, reg, project, req.params.get("appName", ""));
      if (text.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      res.writeBody(text, HTTPStatus.ok, "application/xml");
    } catch (Exception e) {
      logError("Render ems menus failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/micdn/{project}/micdn.xml`：micdn 节点拉取自己的完整配置。
  ///
  /// 配置按节点 IP 选择：节点请求本机配置，服务端用 `?host=` 或对端地址匹配
  /// `MicdnConfig.hosts`。没有匹配的配置就失败，不猜测、不回退到别的节点。
  ///
  /// 只按 `{org.name}` 找 Project；令牌必须等于 `project.key`。
  /// 同时接受 `X-Micdn-Token`、`Authorization: Bearer` 和 `Authorization: Basic`
  /// （Basic 的用户名或口令任一等于 key，与 micdn 的鉴权约定一致）。
  void projectMicdnXml(HTTPServerRequest req, HTTPServerResponse res) {
    ProjectContext project;
    if (!findProject(reg, store, req.params.get("project", ""), project)
        || !micdnTokenAccepted(req, attributeText(project.data, "key"))) {
      writeMicdnUnauthorized(res);
      return;
    }
    try {
      auto host = micdnRequestHost(req);
      auto xml = host.length == 0 ? "" : renderMicdnXmlForProject(project.id, false, host);
      if (xml.length == 0) {
        writeJsonApi(res, errorDocument(404, "没有匹配的 Micdn 配置",
            "no micdn config for project " ~ project.id ~ " and host " ~ host), HTTPStatus.notFound);
        return;
      }
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(xml, HTTPStatus.ok, "application/xml");
    } catch (Exception e) {
      logError("Render micdn.xml failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/micdn/projects/{id}`：管理台聚合视图（密钥脱敏）。
  void projectMicdn(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    MicdnProjectView view;
    try {
      if (!loadMicdnProject(store, reg, id, view)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
        return;
      }
      writeJsonApi(res, micdnProjectDocument(view, cfg.mavenDownloadToken,
          cfg.mavenDownloadToken), HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `PATCH /api/bashub/micdn/projects/{id}/settings`：保存项目级 Micdn 设置。
  void updateProjectMicdnSettings(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      saveMicdnSettings(store, reg, id, body);
      MicdnProjectView view;
      if (!loadMicdnProject(store, reg, id, view)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
        return;
      }
      writeJsonApi(res, micdnProjectDocument(view, cfg.mavenDownloadToken,
          cfg.mavenDownloadToken), HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `POST /api/bashub/micdn/projects/{id}/configs`：新建一份 Micdn 配置。
  void createProjectMicdnConfig(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      createMicdnConfig(store, reg, id, body);
      MicdnProjectView view;
      if (!loadMicdnProject(store, reg, id, view)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
        return;
      }
      writeJsonApi(res, micdnProjectDocument(view, cfg.mavenDownloadToken,
          cfg.mavenDownloadToken), HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `PATCH /api/bashub/micdn/projects/{id}/configs/{configId}`：保存一份配置、节点与 endpoint 绑定。
  void updateProjectMicdnConfig(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto configId = req.params.get("configId", "");
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      MicdnConfigRecord existing;
      if (!loadMicdnConfig(store, reg, id, configId, existing)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no micdn config " ~ configId), HTTPStatus.notFound);
        return;
      }
      saveMicdnConfig(store, reg, id, configId, body);
      MicdnProjectView view;
      if (!loadMicdnProject(store, reg, id, view)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
        return;
      }
      writeJsonApi(res, micdnProjectDocument(view, cfg.mavenDownloadToken,
          cfg.mavenDownloadToken), HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `DELETE /api/bashub/micdn/projects/{id}/configs/{configId}`：删除一份配置。
  void deleteProjectMicdnConfig(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto configId = req.params.get("configId", "");
    try {
      if (!deleteMicdnConfig(store, reg, id, configId)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no micdn config " ~ configId), HTTPStatus.notFound);
        return;
      }
      writeJsonApi(res, okDocument(), HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `POST /api/bashub/micdn/projects/{id}/reload`：让该 Project 所有配置的节点 reload。
  ///
  /// 按每份配置的 `hosts` 找对应的在线 agent，下发 `micdn:reload`；agent 拉取
  /// micdn.xml 后交给本机 root oneshot 校验、安装并 restart micdn。
  /// 返回每个节点的结果，失败不影响其余节点；整体仍回 200，
  /// 由 `data[].ok` 区分（人工操作，不需要 HTTP 层再区分成败）。
  void reloadMicdn(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    MicdnProjectView view;
    try {
      if (!loadMicdnProject(store, reg, id, view)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
        return;
      }
    } catch (Exception e) {
      writeMicdnError(res, e);
      return;
    }
    string[] hosts;
    foreach (ref record; view.configs)
      foreach (host; record.hosts)
        if (!hosts.canFind(host))
          hosts ~= host;
    reloadMicdnHosts(view, hosts, res);
  }

  /// `POST /api/bashub/micdn/projects/{id}/hosts/{host}/reload`：只 reload 指定节点。
  void reloadProjectMicdnHost(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto host = req.params.get("host", "");
    MicdnProjectView view;
    try {
      if (!loadMicdnProject(store, reg, id, view)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
        return;
      }
    } catch (Exception e) {
      writeMicdnError(res, e);
      return;
    }
    bool registered;
    foreach (ref record; view.configs)
      if (record.hosts.canFind(host))
        registered = true;
    if (!registered) {
      writeJsonApi(res, errorDocument(404, "节点未登记", "no micdn config with host " ~ host), HTTPStatus.notFound);
      return;
    }
    reloadMicdnHosts(view, [host], res);
  }

  /// `POST /api/bashub/micdn/projects/{id}/configs/{configId}/reload`：只 reload 一份配置的节点。
  void reloadProjectMicdnConfig(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto configId = req.params.get("configId", "");
    MicdnProjectView view;
    MicdnConfigRecord record;
    try {
      if (!loadMicdnProject(store, reg, id, view) || !loadMicdnConfig(store, reg, id, configId, record)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no micdn config " ~ configId), HTTPStatus.notFound);
        return;
      }
    } catch (Exception e) {
      writeMicdnError(res, e);
      return;
    }
    reloadMicdnHosts(view, record.hosts, res);
  }

  private void reloadMicdnHosts(const MicdnProjectView view, string[] hosts, HTTPServerResponse res) {
    // agent 会话按 Project 的 qualifiedName（BAS_PRINCIPAL 的 project 部分）登记；
    // 不使用显示名称，也不做回退：两者不是同一身份。
    auto projectName = jsonText(view.project["qualifiedName"]).strip;
    if (projectName.length == 0) {
      writeJsonApi(res, errorDocument(500, "Project 缺少 qualifiedName",
          "project.qualifiedName is empty"), HTTPStatus.internalServerError);
      return;
    }
    if (hosts.length == 0) {
      writeJsonApi(res, errorDocument(400, "未登记 micdn 节点", "config.hosts is empty", "hosts"),
          HTTPStatus.badRequest);
      return;
    }

    Json[] entries;
    foreach (host; hosts) {
      auto reply = agents.micdnReload(projectName, host);
      Json entry = ["host": Json(host), "ok": Json(reply.outcome == RequestOutcome.ok)];
      if (reply.data.type == Json.Type.object)
        entry["data"] = reply.data;
      if (reply.error.length > 0)
        entry["error"] = Json(reply.error);
      entries ~= entry;
    }
    Json doc = Json.emptyObject;
    doc["data"] = Json(entries);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/micdn/projects/{id}/configs/{configId}/micdn.xml`：下载一份真实配置（含密钥）。
  void downloadProjectMicdnXml(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto configId = req.params.get("configId", "");
    try {
      auto xml = renderMicdnXmlForConfig(id, configId, false);
      if (xml.length == 0) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no micdn config " ~ configId), HTTPStatus.notFound);
        return;
      }
      res.headers["Cache-Control"] = "no-store";
      res.writeBody(xml, HTTPStatus.ok, "application/xml");
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `GET /api/bashub/micdn/components`：可复用组件目录（bucket key 脱敏）。
  void cdnComponents(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    try {
      Json[] items;
      foreach (ref component; loadAll(store, reg.find("cdn-components")))
        items ~= plainComponent(component);
      items.sort!((a, b) => jsonText(a["name"]) < jsonText(b["name"]));
      auto doc = Json.emptyObject;
      doc["data"] = Json(items);
      writeJsonApi(res, doc, HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `GET /api/bashub/micdn/components/{id}`：组件详情及各 Project 的部署。
  void cdnComponentDetail(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    try {
      Json resource;
      if (!store.fetch(reg.find("cdn-components"), id, Query.init, resource)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no cdn-components with id " ~ id),
            HTTPStatus.notFound);
        return;
      }
      auto component = plainComponent(resource["data"]);
      auto name = jsonText(jsonGet(component, "name"));
      auto kind = jsonText(jsonGet(component, "kind"));
      auto catalog = loadAll(store, reg.find("cdn-components"));
      Json[string] byId;
      foreach (ref item; catalog)
        byId[jsonText(jsonGet(item, "id"))] = plainComponent(item);

      auto orgs = organizationIndex();
      Json[] deployments;
      foreach (ref row; loadAll(store, reg.find("micdn-configs"))) {
        auto projectId = relationshipId(row, "project");
        auto bindings = jsonGet(jsonGet(row, "attributes"), "components");
        if (bindings.type != Json.Type.array)
          continue;
        string boundComponentId;
        foreach (ref binding; bindings) {
          auto bindingId = binding.type == Json.Type.string
              ? jsonText(binding) : jsonText(jsonGet(binding, "componentId"));
          if (bindingId.length == 0 || !(bindingId in byId))
            continue;
          auto bound = byId[bindingId];
          if (jsonText(jsonGet(bound, "name")) == name
              && jsonText(jsonGet(bound, "kind")) == kind) {
            boundComponentId = bindingId;
            break;
          }
        }
        if (boundComponentId.length == 0)
          continue;
        Json projectDoc;
        if (!store.fetch(reg.find("projects"), projectId, Query.init, projectDoc))
          continue;
        auto project = projectDoc["data"];
        auto bound = byId[boundComponentId];
        auto deployment = Json.emptyObject;
        deployment["projectId"] = Json(projectId);
        deployment["projectName"] = Json(attributeText(project, "name"));
        deployment["projectTitle"] = Json(attributeText(project, "title"));
        auto qualifiedName = attributeText(project, "qualifiedName");
        deployment["qualifiedName"] = Json(qualifiedName);
        deployment["componentId"] = Json(boundComponentId);
        auto dot = qualifiedName.indexOf('.');
        auto orgName = dot > 0 ? qualifiedName[0 .. dot] : "";
        if (auto org = orgName in orgs)
          deployment["logoUrl"] = Json(jsonText(jsonGet(*org, "logoUrl")));
        deployment["version"] = Json(componentVersion(bound));
        deployment["contextPath"] = Json(componentContextPath(bound));
        deployments ~= deployment;
      }
      deployments.sort!((a, b) => jsonText(a["projectTitle"]) < jsonText(b["projectTitle"]));
      auto doc = Json.emptyObject;
      doc["data"] = component;
      doc["deployments"] = Json(deployments);
      writeJsonApi(res, doc, HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `POST /api/bashub/micdn/components`：新建组件。
  void createCdnComponent(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      auto kind = jsonText(jsonGet(body, "kind")).strip.toLower;
      auto name = jsonText(jsonGet(body, "name")).strip;
      auto mountName = jsonText(jsonGet(body, "mountName")).strip;
      validateComponentName(kind, name);
      validateMountName(kind, mountName);
      auto spec = normalizeComponentSpec(kind, jsonGet(body, "spec"));
      Row values;
      values["kind"] = Json(kind);
      values["name"] = Json(name);
      values["mount_name"] = Json(mountName);
      values["remark"] = Json(jsonText(jsonGet(body, "remark")));
      values["spec"] = spec;
      auto id = store.insertColumns(reg.find("cdn-components"), values);
      auto doc = Json.emptyObject;
      doc["data"] = componentById(id);
      writeJsonApi(res, doc, HTTPStatus.created);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `PATCH /api/bashub/micdn/components/{id}`：修改组件；bucket key 留空时沿用旧值。
  void updateCdnComponent(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      auto resDef = reg.find("cdn-components");
      Json current;
      if (!store.fetch(resDef, id, Query.init, current)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no cdn-components with id " ~ id), HTTPStatus.notFound);
        return;
      }
      auto attrs = jsonGet(jsonGet(current, "data"), "attributes");
      auto oldKind = attributeText(current["data"], "kind");
      auto kind = jsonText(jsonGet(body, "kind")).strip.toLower;
      if (kind.length == 0)
        kind = oldKind;
      auto name = jsonText(jsonGet(body, "name")).strip;
      if (name.length == 0)
        name = attributeText(current["data"], "name");
      auto mountName = jsonText(jsonGet(body, "mountName")).strip;
      if (mountName.length == 0)
        mountName = attributeText(current["data"], "mountName");
      validateComponentName(kind, name);
      validateMountName(kind, mountName);

      auto inputSpec = jsonGet(body, "spec");
      if (inputSpec.type == Json.Type.undefined)
        inputSpec = jsonGet(attrs, "spec");
      auto spec = normalizeComponentSpec(kind, inputSpec);
      Row values;
      values["kind"] = Json(kind);
      values["name"] = Json(name);
      values["mount_name"] = Json(mountName);
      if (jsonGet(body, "remark").type != Json.Type.undefined)
        values["remark"] = Json(jsonText(jsonGet(body, "remark")));
      values["spec"] = spec;
      store.updateColumns(resDef, id, values);
      auto doc = Json.emptyObject;
      doc["data"] = componentById(id);
      writeJsonApi(res, doc, HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// `DELETE /api/bashub/micdn/components/{id}`：删除组件，并从所有 MicdnConfig 的
  /// `components` 绑定中移除；组件与绑定在同一事务里完成。
  void deleteCdnComponent(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    try {
      auto componentRes = reg.find("cdn-components");
      Json component;
      if (!store.fetch(componentRes, id, Query.init, component)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no cdn-components with id " ~ id), HTTPStatus.notFound);
        return;
      }
      auto projectRes = reg.find("micdn-configs");
      store.transaction({
        Query q;
        q.pageSize = 100000;
        foreach (ref project; dataOf(store.search(projectRes, q))) {
          auto attrs = jsonGet(project, "attributes");
          auto components = jsonGet(attrs, "components");
          if (components.type != Json.Type.array)
            continue;
          Json[] kept;
          bool changed;
          foreach (ref item; components) {
            auto boundId = item.type == Json.Type.string
              ? item.get!string : jsonText(jsonGet(item, "componentId"));
            if (boundId == id)
              changed = true;
            else
              kept ~= item;
          }
          if (!changed)
            continue;
          Row values;
          values["components"] = Json(kept);
          store.updateColumns(projectRes, jsonText(project["id"]), values);
        }
        if (!store.removeColumns(componentRes, id))
          throw new StoreException(null, "cdn component disappeared during delete: " ~ id);
      });
      writeJsonApi(res, okDocument(), HTTPStatus.ok);
    } catch (Exception e) {
      writeMicdnError(res, e);
    }
  }

  /// 机器分发按节点 IP 选择配置；只有一份配置时没有歧义，直接使用它。
  private string renderMicdnXmlForProject(string projectId, bool maskSecrets, string host) {
    MicdnProjectView view;
    if (!loadMicdnProject(store, reg, projectId, view))
      return "";
    if (view.configs.length == 1)
      return renderMicdnXmlForConfig(projectId, view.configs[0].id, maskSecrets);
    foreach (ref record; view.configs) {
      if (record.hosts.canFind(host))
        return renderMicdnXmlForConfig(projectId, record.id, maskSecrets);
    }
    return "";
  }

  private string renderMicdnXmlForConfig(string projectId, string configId, bool maskSecrets) {
    Json project;
    if (!store.fetch(reg.find("projects"), projectId, Query.init, project))
      return "";
    MicdnConfigRecord record;
    if (!loadMicdnConfig(store, reg, projectId, configId, record))
      return "";
    auto data = project["data"];
    auto qualifiedName = attributeText(data, "qualifiedName");
    ensureMicdnDownloadKey(store, reg, projectId, qualifiedName);
    // 重新读取，确保刚生成的下载 key 进入本份 micdn.xml。
    auto settings = readMicdnSettings(store, reg, projectId);
    return renderMicdnXml(composeMicdnConfig(settings, record.config), record.components, qualifiedName,
        attributeText(data, "key"), maskSecrets,
        cfg.mavenDownloadToken, cfg.mavenDownloadToken);
  }

  /// 机器请求的节点地址：显式 `?host=` 优先，否则取对端地址；只去掉端口和 IPv6 方括号。
  private string micdnRequestHost(HTTPServerRequest req) {
    auto explicit = req.query.get("host", "").strip;
    if (explicit.length > 0)
      return explicit;
    auto peer = req.peer.strip;
    if (peer.startsWith("[")) {
      auto close = peer.indexOf(']');
      if (close > 1)
        return peer[1 .. close];
    }
    auto colon = peer.lastIndexOf(':');
    if (colon > 0 && peer[0 .. colon].indexOf(':') < 0)
      return peer[0 .. colon];
    return peer;
  }

  /// 机器配置下载接受 `Bearer <project>:<Project.key>` 或 Basic（用户名 project、口令 key），
  /// 也兼容旧客户端只发 `<Project.key>`。带 Project 名时同时校验 URL 与凭证绑定关系。
  private bool projectTokenAccepted(HTTPServerRequest req, string projectName, string projectKey) {
    auto expected = projectKey.strip;
    if (expected.length == 0)
      return false;
    auto authorization = req.headers.get("Authorization", "").strip;
    if (authorization.length > 7 && authorization[0 .. 6].toLower == "bearer"
        && authorization[6] == ' ')
      return tokenMatchesProject(authorization[7 .. $], projectName, expected);
    if (authorization.length > 6 && authorization[0 .. 5].toLower == "basic"
        && authorization[5] == ' ') {
      try {
        auto text = cast(string) Base64.decode(authorization[6 .. $].strip);
        auto colon = text.indexOf(':');
        return colon > 0 && tokenEquals(text[0 .. colon], projectName)
            && tokenEquals(text[colon + 1 .. $], expected);
      } catch (Exception)
        return false;
    }
    return false;
  }

  private void writeConfigUnauthorized(HTTPServerResponse res) {
    res.headers["WWW-Authenticate"] = `Bearer realm="basctl"`;
    res.headers["Cache-Control"] = "no-store";
    res.writeBody("config requires Authorization: Bearer <project>:<Project.key> or Basic <project>:<Project.key>",
        HTTPStatus.unauthorized, "text/plain; charset=utf-8");
  }

  private bool micdnTokenAccepted(HTTPServerRequest req, string projectKey) {
    auto expected = projectKey.strip;
    if (expected.length == 0)
      return false;
    if (tokenEquals(req.headers.get("X-Micdn-Token", ""), expected))
      return true;

    auto authorization = req.headers.get("Authorization", "").strip;
    if (authorization.length > 7 && authorization[0 .. 6].toLower == "bearer"
        && authorization[6] == ' ')
      return tokenEquals(authorization[7 .. $], expected);
    if (authorization.length > 6 && authorization[0 .. 5].toLower == "basic"
        && authorization[5] == ' ') {
      try {
        auto text = cast(string) Base64.decode(authorization[6 .. $].strip);
        auto colon = text.indexOf(':');
        if (colon < 0)
          return tokenEquals(text, expected);
        return tokenEquals(text[0 .. colon], expected) || tokenEquals(text[colon + 1 .. $], expected);
      } catch (Exception)
        return false;
    }
    return false;
  }

  private bool tokenEquals(string supplied, string expected) {
    auto actual = supplied.strip;
    if (actual.length != expected.length)
      return false;
    ubyte diff;
    foreach (i; 0 .. actual.length)
      diff |= cast(ubyte)(actual[i] ^ expected[i]);
    return diff == 0;
  }

  private bool tokenMatchesProject(string supplied, string projectName, string expected) {
    auto actual = supplied.strip;
    auto colon = actual.indexOf(':');
    if (colon > 0 && colon + 1 < actual.length)
      return tokenEquals(actual[0 .. colon], projectName)
          && tokenEquals(actual[colon + 1 .. $], expected);
    return tokenEquals(actual, expected);
  }

  private void writeMicdnUnauthorized(HTTPServerResponse res) {
    res.headers["WWW-Authenticate"] = `Basic realm="micdn"`;
    res.headers["Cache-Control"] = "no-store";
    res.writeBody("micdn config requires a token (Authorization: Bearer/Basic or X-Micdn-Token)",
        HTTPStatus.unauthorized, "text/plain; charset=utf-8");
  }

  /// 组件版本取实际来源坐标：jar 的最后一段、npm 的最后一个 @ 之后；无法识别时为空。
  private string componentVersion(Json component) {
    auto spec = jsonGet(component, "spec");
    Json source;
    if (jsonText(jsonGet(component, "kind")) == "www_doc")
      source = jsonGet(spec, "source");
    else {
      auto sources = jsonGet(spec, "sources");
      if (sources.type == Json.Type.array && sources.length > 0)
        source = sources[0];
    }
    auto kind = jsonText(jsonGet(source, "kind"));
    auto sourceRef = jsonText(jsonGet(source, "ref"));
    if (kind == "npm") {
      auto at = sourceRef.lastIndexOf('@');
      return at > 0 ? sourceRef[(at + 1) .. $] : "";
    }
    if (kind == "jar") {
      auto parts = sourceRef.split(":");
      return parts.length >= 3 ? parts[$ - 1] : "";
    }
    return "";
  }

  private string componentContextPath(Json component) {
    auto mount = jsonText(jsonGet(component, "mountName"));
    return (jsonText(jsonGet(component, "kind")) == "www_doc" ? "/www/" : "/asset/") ~ mount;
  }

  private Json componentById(string id) {
    Json component;
    if (!store.fetch(reg.find("cdn-components"), id, Query.init, component))
      throw new MicdnConfigException("id", "组件不存在: " ~ id);
    return plainComponent(component["data"]);
  }

  private void writeMicdnError(HTTPServerResponse res, Exception e) {
    if (auto ce = cast(MicdnConfigException) e) {
      if (ce.field == "project") {
        writeJsonApi(res, errorDocument(404, "记录不存在", ce.msg), HTTPStatus.notFound);
        return;
      }
      writeJsonApi(res, errorDocument(400, "Micdn 配置不合法", ce.msg, ce.field), HTTPStatus.badRequest);
      return;
    }
    if (auto de = cast(DaoException) e) {
      if (de.msg.indexOf("duplicate key value violates unique constraint") >= 0) {
        writeJsonApi(res, errorDocument(409, "数据冲突", "名称或挂载名已存在"), HTTPStatus.conflict);
      } else if (de.msg.indexOf("violates foreign key constraint") >= 0) {
        writeJsonApi(res, errorDocument(409, "关联数据冲突", "组件仍被 Project 引用，或 Project 不存在"),
            HTTPStatus.conflict);
      } else {
        logError("Micdn data error: %s", de.msg);
        writeJsonApi(res, errorDocument(500, "数据访问失败", de.msg), HTTPStatus.internalServerError);
      }
      return;
    }
    logError("Micdn config error: %s", e.msg);
    writeJsonApi(res, errorDocument(500, "Micdn 配置处理失败", e.msg), HTTPStatus.internalServerError);
  }

  /// `GET /api/bashub/config/{project}/script/{host}`：按 Host.ip 生成该主机的检查脚本。
  void projectHostScript(HTTPServerRequest req, HTTPServerResponse res) {
    ProjectContext project;
    if (!resolveSetlineProject(reg, store, req.params.get("project", ""), req.headers.get("ip", ""), project)) {
      res.writeBody("", HTTPStatus.notFound);
      return;
    }
    try {
      auto text = renderHostScript(store, reg, project, req.params.get("host", ""));
      if (text.length == 0) {
        res.writeBody("", HTTPStatus.notFound);
        return;
      }
      res.writeBody(text, HTTPStatus.ok, "text/x-shellscript");
    } catch (Exception e) {
      logError("Render host script failed: %s", e.msg);
      res.writeBody("", HTTPStatus.internalServerError);
    }
  }

  /// `GET /api/bashub/monitor/agents/{project}/channel`：basctl 的出站 WebSocket。
  ///
  /// 鉴权在升级前完成：`Authorization: Bearer <project>:<Project.key>` 不对就直接 401，
  /// 也兼容只发 `<Project.key>` 的旧客户端。
  /// 这样未认证的连接拿不到一个字节的协议，也不会在登记册里留下任何痕迹。
  void projectAgents(HTTPServerRequest req, HTTPServerResponse res) {
    auto name = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, name, project)) {
      res.writeBody("", HTTPStatus.unauthorized);
      return;
    }

    string supplied;
    auto expected = attributeText(project.data, "key");
    if (expected.length == 0 || !bearer(req.headers.get("Authorization", ""), supplied)
        || !tokenMatchesProject(supplied, name, expected)) {
      res.writeBody("", HTTPStatus.unauthorized);
      return;
    }
    // 身份 = project + agent 上报的服务器 IP：同一 project 的多台机器各占一条连接。
    // 头里可以带多个地址（多网卡）；只接受 project / hosts 里声明过的那个，命中才放行。
    auto reportedIps = ipHeaderAddresses(req.headers.get("ip", ""));
    if (reportedIps.length == 0) {
      writeJsonApi(res, errorDocument(400, "请求参数非法",
          "agent must report a valid ip in the `ip` header; got: " ~ req.headers.get("ip", ""), "ip"),
          HTTPStatus.badRequest);
      return;
    }
    string agentIp;
    if (!matchHostIp(reg, store, project, reportedIps, agentIp)) {
      writeJsonApi(res, errorDocument(403, "来源 IP 未授权",
          "agent ip does not match any host of project " ~ name ~ ": " ~ reportedIps.join(","), "ip"),
          HTTPStatus.forbidden);
      return;
    }
    auto health = HealthSchedule(cfg.agentHealthIntervalSeconds, cfg.agentHealthStartMinute,
        cfg.agentHealthEndMinute);
    auto groupName = req.headers.get("X-Bas-Group", "").strip;
    if (groupName.length == 0)
      groupName = "default_group";
    // 自动组网：agent 都先以候选身份连 hub；组网模式复用 relay 循环。
    auto relay = req.headers.get("X-Bas-Role", "").strip == "relay"
        || req.headers.get("X-Bas-Group", "").length > 0;
    string[] allowed;
    if (relay) {
      Query hq;
      hq.pageSize = 100000;
      hq.addFilter("project", project.id);
      foreach (host; dataOf(store.search(reg.find("hosts"), hq))) {
        auto hostIp = attributeText(host, "ip").strip;
        if (hostIp.length)
          allowed ~= hostIp;
      }
    }
    ushort listenPort = 19080;
    try
      listenPort = attributeText(project.data, "agentListenPort").strip.to!ushort;
    catch (Exception) {
    }
    serveAgentSocket(agents, name, project.id, agentIp, req, res, health,
        HeartbeatInterval, relay, allowed, groupName, listenPort);
  }

  /// `org.name` → 机构展示信息（标题/简称/Logo）；监控卡片用它替掉主机名当大标题。
  private Json[string] organizationIndex() {
    Json[string] index;
    try {
      Query q;
      q.pageSize = 100000;
      foreach (org; dataOf(store.search(reg.find("organizations"), q))) {
        auto name = attributeText(org, "name");
        if (!name.length)
          continue;
        index[name] = Json([
            "name": Json(name),
            "title": Json(attributeText(org, "title")),
            "shortTitle": Json(attributeText(org, "shortTitle")),
            "logoUrl": Json(attributeText(org, "logoUrl")),
          ]);
      }
    } catch (Exception e) {
      // 机构信息只是展示增强，查不到不能把在线状态一起弄挂
      logWarn("Load organizations for agent cards failed: %s", e.msg);
    }
    return index;
  }

  /// 给在线节点补 `org`：project 名是 `org.name`，取第一个 `.` 之前的部分查机构。
  /// 配置里的 webapp 标题索引：agent 只报 context/uri，标题由 bashub 反查，不扩协议。
  private static struct WebappTitles {
    string[string] byContext;
    string[string] byGav;
  }

  /// `gav://group:artifact[:classifier]:version` → `group:artifact`（版本/分类不参与匹配）。
  private static string gavKey(string uri) {
    if (!uri.startsWith("gav://"))
      return "";
    auto parts = uri["gav://".length .. $].split(":");
    return parts.length >= 2 ? parts[0] ~ ":" ~ parts[1] : "";
  }

  private static string normalizeWebappContext(string context) {
    auto value = context.strip;
    if (value.length == 0)
      return "/";
    if (!value.startsWith("/"))
      value = "/" ~ value;
    if (value.length > 1 && value.endsWith("/"))
      value = value[0 .. $ - 1];
    return value;
  }

  /// 读该 project 的 webapp 配置：context / artifact(gav) → artifact.title。
  private WebappTitles webappTitles(string projectId) {
    WebappTitles index;
    Query q;
    q.pageSize = 100000;
    q.addFilter("project", projectId);
    q.includes = ["artifact"];
    auto document = store.search(reg.find("webapps"), q);

    string[string] artifactTitles;
    string[string] artifactGavs;
    auto included = document["included"];
    if (included.type == Json.Type.array)
      foreach (ref item; included) {
      if (jsonText(item["type"]) != "artifacts")
        continue;
      auto id = jsonText(item["id"]);
      auto attrs = item["attributes"];
      artifactTitles[id] = jsonText(attrs["title"]);
      auto group = jsonText(attrs["groupId"]);
      auto name = jsonText(attrs["artifactId"]);
        if (group.length > 0 && name.length > 0)
          artifactGavs[id] = group ~ ":" ~ name;
      }

    auto data = document["data"];
    if (data.type == Json.Type.array)
      foreach (ref row; data) {
      if (row.type != Json.Type.object)
        continue;
      auto artifactData = jsonGet(jsonGet(jsonGet(row, "relationships"), "artifact"), "data");
      auto artifactId = artifactData.type == Json.Type.object ? jsonText(artifactData["id"]) : "";
      auto title = "";
      if (auto found = artifactId in artifactTitles)
        title = *found;
      auto context = jsonText(jsonGet(jsonGet(row, "attributes"), "contextPath"));
      if (context.length > 0)
        index.byContext[normalizeWebappContext(context)] = title;
      if (auto gav = artifactId in artifactGavs)
        index.byGav[*gav] = title;
    }
    return index;
  }

  /// 一台 server 上期望运行的 webapp：uri 含组件与版本，context/urls 与 server.xml 同源。
  private static struct PlannedApp {
    string uri;
    string context;
    string[] urls;
  }

  private static struct ServerPlan {
    string id;
    long httpPort;
    PlannedApp[] apps;
  }

  /// 按 project 建「每台 server 期望运行什么」；以 server 的重启粒度对齐。
  private ServerPlan[string] projectPlans(string projectId) {
    ServerPlan[string] plans;
    Query farmQuery;
    farmQuery.pageSize = 100000;
    farmQuery.addFilter("project", projectId);
    auto farmDoc = store.search(reg.find("farms"), farmQuery);
    string[] farmIds;
    foreach (ref farm; farmDoc["data"])
      if (farm.type == Json.Type.object)
        farmIds ~= jsonText(farm["id"]);
    if (farmIds.length == 0)
      return plans;

    Query serverQuery;
    serverQuery.pageSize = 100000;
    serverQuery.addFilter("farm.id", farmIds.join(","));
    auto serverDoc = store.search(reg.find("servers"), serverQuery);
    string[string] serverQualified;
    foreach (ref server; serverDoc["data"]) {
      if (server.type != Json.Type.object)
        continue;
      // 用服务端派生属性，避免依赖 store.search 是否带出 relationships。
      auto qualified = attributeText(server, "qualifiedName");
      if (qualified.length == 0)
        continue;
      serverQualified[jsonText(server["id"])] = qualified;
      ServerPlan plan;
      plan.id = qualified;
      plan.httpPort = attributeLong(server, "httpPort");
      plans[qualified] = plan;
    }

    Query appQuery;
    appQuery.pageSize = 100000;
    appQuery.addFilter("project", projectId);
    auto appDoc = store.search(reg.find("webapps"), appQuery);
    foreach (ref row; appDoc["data"]) {
      if (row.type != Json.Type.object)
        continue;
      auto attrs = row["attributes"];
      if (jsonText(jsonGet(attrs, "enabled")) == "false")
        continue;
      // webapp 的 `gav` 属性由后端按 artifact + version 算好，和 server.xml 的 uri 同源。
      auto gav = jsonText(jsonGet(attrs, "gav"));
      if (gav.length == 0)
        continue;
      PlannedApp app;
      app.uri = "gav://" ~ gav;
      app.context = normalizeWebappContext(jsonText(jsonGet(attrs, "contextPath")));
      app.urls = attributeStrings(row, "urls");
      foreach (serverId; relationshipIds(row, "targets")) {
        if (serverId !in serverQualified)
          continue;
        auto qualified = serverQualified[serverId];
        if (auto plan = qualified in plans)
          (*plan).apps ~= app;
      }
    }
    return plans;
  }

  private static string planAppKey(string uri, string context) {
    return uri ~ "|" ~ context;
  }

  private static string sortedUrls(const string[] urls) {
    auto copy = urls.dup;
    copy.sort;
    return copy.join(",");
  }

  private static string appUri(Json app) {
    return jsonText(jsonGet(app, "uri"));
  }

  private static string appContext(Json app) {
    return normalizeWebappContext(jsonText(jsonGet(app, "context")));
  }

  private static string appUrls(Json app) {
    string[] urls;
    auto items = jsonGet(app, "urls");
    if (items.type == Json.Type.array)
      foreach (ref item; items)
        urls ~= jsonText(item);
    return sortedUrls(urls);
  }

  /// agent 已下发的配置（declared）是否与 hub 的期望一致：应用集合、urls 与端口。
  private static bool planDelivered(const ServerPlan plan, Json declaredServer) {
    if (declaredServer.type != Json.Type.object)
      return false;
    string[string] declared;
    auto apps = jsonGet(declaredServer, "webapps");
    if (apps.type == Json.Type.array) {
      foreach (ref app; apps) {
        if (app.type != Json.Type.object)
          continue;
        declared[planAppKey(appUri(app), appContext(app))] = appUrls(app);
      }
    }
    if (declared.length != plan.apps.length)
      return false;
    foreach (ref app; plan.apps) {
      auto key = planAppKey(app.uri, app.context);
      if (auto found = key in declared) {
        if (*found != sortedUrls(app.urls))
          return false;
      } else {
        return false;
      }
    }
    // 端口 0 表示自动分配，agent 的 declared 里可能不写这个字段；缺失按 0 处理。
    auto portJson = jsonGet(declaredServer, "httpPort");
    auto declaredPort = portJson.type == Json.Type.int_ ? portJson.get!long : 0;
    return declaredPort == plan.httpPort;
  }

  private static Json deployItem(string action, string uri, string context, string reason) {
    Json item = Json.emptyObject;
    item["action"] = Json(action);
    if (uri.length > 0)
      item["uri"] = Json(uri);
    if (context.length > 0)
      item["context"] = Json(context);
    if (reason.length > 0)
      item["reason"] = Json(reason);
    return item;
  }

  /// 运行态与期望的差异：缺的待加载、多的待删除、同 key 但 urls/端口不同待重启。
  private static Json[] runningDiffs(const ServerPlan plan, Json instance) {
    Json[] items;
    string[string] expected;
    foreach (ref app; plan.apps)
      expected[planAppKey(app.uri, app.context)] = sortedUrls(app.urls);

    bool[string] running;
    auto apps = jsonGet(instance, "webapps");
    if (apps.type == Json.Type.array) {
      foreach (ref app; apps) {
        if (app.type != Json.Type.object)
          continue;
        auto uri = appUri(app);
        auto context = appContext(app);
        auto key = planAppKey(uri, context);
        running[key] = true;
        if (auto found = key in expected) {
          if (*found != appUrls(app))
            items ~= deployItem("restart", uri, context, "urls");
        } else {
          items ~= deployItem("remove", uri, context, "");
        }
      }
    }
    foreach (ref app; plan.apps) {
      if (planAppKey(app.uri, app.context) in running)
        continue;
      items ~= deployItem("load", app.uri, app.context, "");
    }
    if (plan.httpPort > 0) {
      auto portJson = jsonGet(instance, "httpPort");
      auto actual = portJson.type == Json.Type.int_ ? portJson.get!long : -1;
      if (actual != plan.httpPort) {
        Json item = deployItem("restart", "", "", "port");
        item["configured"] = Json(plan.httpPort);
        item["running"] = Json(actual);
        items ~= item;
      }
    }
    return items;
  }

  /// 在 plan 里找实例对应的 server；老 agent 可能只报 server name，project 内唯一时按后缀兜底。
  private static string findServerKey(ServerPlan[string] plans, string id) {
    if (id in plans)
      return id;
    if (id.length == 0 || id.indexOf(".") >= 0)
      return "";
    string matched;
    foreach (key, _; plans) {
      if (!key.endsWith("." ~ id))
        continue;
      if (matched.length > 0)
        return "";
      matched = key;
    }
    return matched;
  }

  /// 给每个在线实例补 `deployment`：ok / undelivered / restart / unknown；
  /// 停着的实例只有 `declared`：配置一致就按 ok，只有未下发才补 `undelivered`。
  private Json withDeploymentState(Json agentsJson) {
    ServerPlan[string][string] cache;
    foreach (ref agent; agentsJson) {
      if (agent.type != Json.Type.object)
        continue;
      auto projectId = jsonText(agent["projectId"]);
      auto report = jsonGet(agent, "basReport");
      if (projectId.length == 0 || report.type != Json.Type.object)
        continue;
      if (projectId !in cache)
        cache[projectId] = projectPlans(projectId);
      auto plans = cache[projectId];

      Json[string] declaredById;
      auto declared = jsonGet(report, "declared");
      if (declared.type == Json.Type.array) {
        foreach (ref server; declared) {
          if (server.type == Json.Type.object)
            declaredById[jsonText(server["id"])] = server;
        }
      }
      auto instances = jsonGet(report, "instances");
      bool[string] runningIds;
      if (instances.type == Json.Type.array) {
        foreach (ref instance; instances) {
          if (instance.type != Json.Type.object)
            continue;
          auto id = jsonText(instance["id"]);
          runningIds[id] = true;
          auto planKey = findServerKey(plans, id);
          if (planKey.length == 0) {
            Json unknown = Json.emptyObject;
            unknown["state"] = Json("unknown");
            instance["deployment"] = unknown;
            continue;
          }
          auto plan = plans[planKey];
          Json declaredServer;
          if (auto found = id in declaredById)
            declaredServer = *found;
          if (!planDelivered(plan, declaredServer)) {
            Json undelivered = Json.emptyObject;
            undelivered["state"] = Json("undelivered");
            instance["deployment"] = undelivered;
            continue;
          }
          auto items = runningDiffs(plan, instance);
          Json deploy = Json.emptyObject;
          deploy["state"] = Json(items.length > 0 ? "restart" : "ok");
          if (items.length > 0)
            deploy["items"] = Json(items);
          instance["deployment"] = deploy;
        }
      }

      if (declared.type == Json.Type.array) {
        foreach (ref server; declared) {
          if (server.type != Json.Type.object)
            continue;
          auto id = jsonText(server["id"]);
          if (id.length == 0 || id in runningIds)
            continue;
          auto planKey = findServerKey(plans, id);
          if (planKey.length == 0) {
            Json unknown = Json.emptyObject;
            unknown["state"] = Json("unknown");
            server["deployment"] = unknown;
            continue;
          }
          auto plan = plans[planKey];
          Json deploy = Json.emptyObject;
          deploy["state"] = Json(planDelivered(plan, server) ? "ok" : "undelivered");
          server["deployment"] = deploy;
        }
      }
    }
    return agentsJson;
  }

  private static string webappTitleOf(const WebappTitles titles, string context, string uri) {
    auto gav = gavKey(uri);
    if (gav.length > 0) {
      if (auto found = gav in titles.byGav) {
        if ((*found).length > 0)
          return *found;
      }
    }
    if (auto found = normalizeWebappContext(context) in titles.byContext)
      return *found;
    return "";
  }

  /// 一组实例里有没有 webapps 数组；运行中的 instances 与声明的 declared 都要看。
  private static bool hasWebappArray(Json items) {
    if (items.type != Json.Type.array)
      return false;
    foreach (ref item; items) {
      if (jsonGet(item, "webapps").type == Json.Type.array)
        return true;
    }
    return false;
  }

  /// 给一组实例的 webapp 补 `title`：先按 gav 反查，再按 context。
  private static void addWebappTitles(Json items, const WebappTitles titles) {
    if (items.type != Json.Type.array)
      return;
    foreach (ref instance; items) {
      if (instance.type != Json.Type.object)
        continue;
      auto webapps = instance["webapps"];
      if (webapps.type != Json.Type.array)
        continue;
      foreach (ref webapp; webapps) {
        if (webapp.type != Json.Type.object)
          continue;
        auto title = webappTitleOf(titles, jsonText(webapp["context"]), jsonText(webapp["uri"]));
        if (title.length > 0)
          webapp["title"] = Json(title);
      }
    }
  }

  /// 给 agent 上报的每个 webapp 补 `title`（运行中的 instances 与停止的 declared 都补）。
  private Json withWebappTitles(Json agentsJson) {
    WebappTitles[string] cache;
    foreach (ref item; agentsJson) {
      if (item.type != Json.Type.object)
        continue;
      auto report = item["basReport"];
      if (report.type != Json.Type.object)
        continue;
      auto instances = jsonGet(report, "instances");
      auto declared = jsonGet(report, "declared");
      if (!hasWebappArray(instances) && !hasWebappArray(declared))
        continue;
      auto projectId = jsonText(item["projectId"]);
      if (projectId.length == 0)
        continue;
      if (projectId !in cache)
        cache[projectId] = webappTitles(projectId);
      auto titles = projectId in cache;
      addWebappTitles(instances, *titles);
      addWebappTitles(declared, *titles);
    }
    return agentsJson;
  }

  /// 监控卡片的大标题用 project 的说明（title）；机构信息只留给 Logo。
  private Json withProjectInfo(Json agentsJson) {
    auto index = organizationIndex();
    string[string] titles;
    foreach (ref item; agentsJson) {
      auto projectName = jsonText(item["project"]);
      auto dot = projectName.indexOf('.');
      auto orgName = dot > 0 ? projectName[0 .. dot] : "";
      if (auto found = orgName in index)
        item["org"] = *found;
      auto projectId = jsonText(item["projectId"]);
      if (projectId.length == 0)
        continue;
      if (projectId !in titles) {
        ProjectContext context;
        titles[projectId] = findProjectById(reg, store, projectId, context)
            ? attributeText(context.data, "title") : "";
      }
      auto title = projectId in titles;
      if ((*title).length > 0)
        item["projectTitle"] = Json(*title);
    }
    return agentsJson;
  }

  /// `GET /api/bashub/monitor/agents/status`：在线节点现状，只在线的、只留最近一次。
  void agentStatus(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto project = req.query.get("project", "").strip;
    Json agentsJson;
    try
      agentsJson = agents.status(project);
    catch (Exception e) {
      logError("Collect agent status failed: %s", e.msg);
      writeJsonApi(res, errorDocument(500, "在线节点查询失败", e.msg), HTTPStatus.internalServerError);
      return;
    }
    // 标题/机构/应用名只是展示增强，数据库装饰失败不能让整个监控页 500。
    try
      agentsJson = withProjectInfo(agentsJson);
    catch (Exception e)
      logWarn("Decorate agent projects failed: %s", e.msg);
    try
      agentsJson = withWebappTitles(agentsJson);
    catch (Exception e)
      logWarn("Decorate agent webapps failed: %s", e.msg);
    try
      agentsJson = withDeploymentState(agentsJson);
    catch (Exception e)
      logWarn("Decorate agent deployment state failed: %s", e.msg);
    auto doc = Json.emptyObject;
    doc["agents"] = agentsJson;
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/monitor/agents/summary`：在线列表轻量摘要，不返回 OS 与 webapps。
  void agentSummary(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto project = req.query.get("project", "").strip;
    auto doc = Json.emptyObject;
    doc["agents"] = withProjectInfo(agents.summary(project));
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/monitor/agents/{project}/endpoints`：代理端点与后端健康。
  ///
  /// 在线节点的快照优先；节点离线时用 `mon_endpoint_health` 的最后一份，并带 `stale`。
  void agentEndpoints(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      writeJsonApi(res, errorDocument(404, "项目不存在", "project not found"), HTTPStatus.notFound);
      return;
    }

    Json[string] liveByIp;
    bool[string] onlineIps;
    foreach (session; agents.sessionsOf(projectName)) {
      onlineIps[session.ip] = true;
      if (session.proxyKnown)
        liveByIp[session.ip] = session.proxyNode();
    }

    Json[string] storedByIp;
    auto persisted = agents.endpointLatest(project.id);
    if (persisted.type == Json.Type.array)
      foreach (item; persisted.get!(Json[])) {
        auto ip = jsonText(item["ip"]).strip;
        if (ip.length > 0)
          storedByIp[ip] = item;
      }

    auto staleAfter = cfg.agentHealthIntervalSeconds > 0
        ? cast(long) cfg.agentHealthIntervalSeconds * 2 : 900L;

    // 一个代理节点只有一个 HAProxy stats socket；同一 IP 上的多个端点共用这份
    // 后端状态，所以按 IP 合并，避免在界面上重复展示同一份快照。
    Json[][string] endpointsByIp;
    foreach (endpoint; dataOf(store.search(reg.find("endpoints"), projectEndpointQuery(project.id)))) {
      auto name = attributeText(endpoint, "name");
      auto domain = attributeText(endpoint, "domain");
      foreach (part; attributeText(endpoint, "ips").split(",")) {
        auto ip = part.strip;
        if (ip.length == 0)
          continue;
        endpointsByIp[ip] ~= Json(["name": Json(name), "domain": Json(domain)]);
      }
    }

    string[] ips;
    foreach (ip, _; endpointsByIp)
      ips ~= ip;
    ips.sort();

    Json[] nodes;
    foreach (ip; ips) {
      Json node = Json.emptyObject;
      node["ip"] = Json(ip);
      node["endpoints"] = Json(endpointsByIp[ip]);
      Json snapshot;
      long age = -1;
      if (auto live = ip in liveByIp) {
        node["online"] = Json(true);
        node["sampledAt"] = (*live)["sampledAt"];
        if ((*live)["ageSeconds"].type == Json.Type.int_)
          age = (*live)["ageSeconds"].get!long;
        snapshot = (*live)["snapshot"];
      } else if (ip in onlineIps) {
        // 节点在线但没报 proxy：说明它没有应用代理或还没到第一个采样点，
        // 不能拿旧库里的快照冒充现状。
        node["online"] = Json(true);
        node["sampledAt"] = Json("");
      } else if (auto stored = ip in storedByIp) {
        node["online"] = Json(false);
        node["sampledAt"] = (*stored)["sampledAt"];
        if ((*stored)["ageSeconds"].type == Json.Type.int_)
          age = (*stored)["ageSeconds"].get!long;
        snapshot = (*stored)["snapshot"];
      } else {
        node["online"] = Json(false);
        node["sampledAt"] = Json("");
      }
      node["ageSeconds"] = Json(age);
      node["stale"] = Json(age >= 0 && age >= staleAfter);
      bool available;
      if (snapshot.type == Json.Type.object) {
        if (snapshot["available"].type == Json.Type.bool_)
          available = snapshot["available"].get!bool;
        if (snapshot["servers"].type == Json.Type.array)
          node["servers"] = snapshot["servers"];
        if (snapshot["truncated"].type == Json.Type.bool_)
          node["truncated"] = snapshot["truncated"];
      }
      node["available"] = Json(available);
      if (node["servers"].type == Json.Type.undefined)
        node["servers"] = Json(Json[].init);
      nodes ~= node;
    }
    auto doc = Json.emptyObject;
    doc["nodes"] = Json(nodes);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/monitor/agents/{project}/history?days=180`
  /// 一次返回 project 的原始运行采样；按 server/天聚合与单 server 视图都在 SPA 本地完成。
  void agentHistory(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    long daysCount;
    if (!queryLong(req, "days", daysCount) || daysCount < 1 || daysCount > 180) {
      writeJsonApi(res, errorDocument(400, "请求参数非法", "days must be between 1 and 180", "days"),
          HTTPStatus.badRequest);
      return;
    }
    auto projectName = req.params.get("project", "");
    ProjectContext project;
    if (!findProject(reg, store, projectName, project)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no project with name " ~ projectName),
          HTTPStatus.notFound);
      return;
    }
    if (!agents.hasHistory) {
      writeJsonApi(res, errorDocument(503, "运行历史不可用", "agent history is not configured"),
          HTTPStatus.serviceUnavailable);
      return;
    }
    try {
      auto doc = agents.history(project.id, projectName, cast(int) daysCount);
      doc["onlineAgents"] = Json(cast(long) agents.sessionsOf(projectName).length);
      writeJsonApi(res, doc, HTTPStatus.ok);
    } catch (Exception e) {
      logError("Query agent history failed: %s", e.msg);
      writeJsonApi(res, errorDocument(500, "运行历史查询失败", e.msg), HTTPStatus.internalServerError);
    }
  }

  /**
   * 选一台在线 agent：`?agent=<ip>` 精确指定；只有一台时省略即可；多台且没指定返回 409。
   *
   * 返回 null 时响应已经写好（404 离线 / 409 需要指定）。
   */
  private AgentSession pickAgent(HTTPServerRequest req, HTTPServerResponse res, string project) {
    auto ip = req.query.get("agent", "").strip;
    if (ip.length) {
      auto session = agents.find(project, ip);
      if (session is null)
        writeJsonApi(res, errorDocument(404, "节点不在线", "agent offline: " ~ project ~ "@" ~ ip),
            HTTPStatus.notFound);
      return session;
    }
    auto sessions = agents.sessionsOf(project);
    if (sessions.length == 0) {
      writeJsonApi(res, errorDocument(404, "节点不在线", "agent offline: " ~ project), HTTPStatus.notFound);
      return null;
    }
    if (sessions.length == 1)
      return sessions[0];
    string[] ips;
    foreach (session; sessions)
      ips ~= session.ip;
    writeJsonApi(res, errorDocument(409, "请指定 agent",
        "multiple agents online for " ~ project ~ " (" ~ ips.join(",") ~ "); pass ?agent=<ip>", "agent"),
        HTTPStatus.conflict);
    return null;
  }

  /// 配置资源写入后，让在线 agent 重新拉 server.xml。
  void configChanged() {
    agents.refreshConfigAll();
  }

  /// `POST /api/bashub/monitor/agents/{project}/health`：请该 project 的在线节点立即采样。
  ///
  /// 只负责下发 `report:health`；真正的快照随后由 `report:health` 通知到达。返回 202。
  void agentHealth(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    auto project = req.params.get("project", "");
    if (agents.sessionsOf(project).length == 0) {
      writeJsonApi(res, errorDocument(404, "节点不在线", "no online agent to sample: " ~ project),
          HTTPStatus.notFound);
      return;
    }
    auto count = agents.requestHealth(project);
    auto doc = Json.emptyObject;
    doc["requested"] = Json(count);
    if (count == 0)
      doc["throttled"] = Json(true);
    writeJsonApi(res, doc, HTTPStatus.accepted);
  }

  /// `POST /api/bashub/monitor/agents/health`：请所有在线 project 各采样一次。
  void agentHealthAll(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    auto count = agents.requestHealthAll();
    auto doc = Json.emptyObject;
    doc["requested"] = Json(count);
    writeJsonApi(res, doc, HTTPStatus.accepted);
  }

  /// `POST /api/bashub/monitor/agents/{project}/report`：要求在线 agent 立即刷新配置并上报。
  ///
  /// `report:now` 没有 body 回执，真正的 `report:os` / `report:bas` 会随后到达并覆盖快照；
  /// 因此这里只表示「指令已入队」，返回 202。
  void agentReportNow(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    auto project = req.params.get("project", "");
    auto session = pickAgent(req, res, project);
    if (session is null)
      return;
    if (!session.supportsPrimitive("config:refresh") && !session.supportsPrimitive("report:now")) {
      writeJsonApi(res, errorDocument(409, "节点不支持该指令", "unsupported:config:refresh"),
          HTTPStatus.conflict);
      return;
    }
    agents.reportNow(project, session.ip);
    writeJsonApi(res, okDocument(), HTTPStatus.accepted);
  }

  /// `POST /api/bashub/monitor/agents/{project}/service/{action}`：对在线节点上的实例执行启停。
  ///
  /// body 只有 `{"instance":"farm.server"}`，`action` 取 `start` / `stop` / `restart`。
  /// agent 按 `hello.supports` 的能力协商接收，动作完成后以 `result` 回执快照里的
  /// `{state, pid?}`；hub 等到回执再返回，不把「已入队」伪装成「已执行」。
  void agentService(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    auto action = req.params.get("action", "");
    if (action != "start" && action != "stop" && action != "restart") {
      writeJsonApi(res, errorDocument(400, "请求参数非法",
          "action must be start, stop or restart: " ~ action, "action"), HTTPStatus.badRequest);
      return;
    }

    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    auto instance = jsonText(jsonGet(body, "instance")).strip;
    if (!plainName(instance)) {
      writeJsonApi(res, errorDocument(400, "请求参数非法",
          "instance must be a plain name: " ~ instance, "instance"), HTTPStatus.badRequest);
      return;
    }

    auto project = req.params.get("project", "");
    auto session = pickAgent(req, res, project);
    if (session is null) {
      recordServerEvent(req, project, instance, action, "", false, "agent unavailable");
      return;
    }
    auto reply = agents.service(project, action, instance, ServiceTimeoutSeconds.seconds, session.ip);
    recordServerEvent(req, project, instance, action, session.ip, reply.outcome == RequestOutcome.ok, reply.error);
    final switch (reply.outcome) {
    case RequestOutcome.ok: {
      auto doc = Json.emptyObject;
      doc["data"] = reply.data.type == Json.Type.object ? reply.data : Json.emptyObject;
      writeJsonApi(res, doc, HTTPStatus.ok);
      break;
    }
    case RequestOutcome.offline:
      writeJsonApi(res, errorDocument(404, "节点不在线", reply.error), HTTPStatus.notFound);
      break;
    case RequestOutcome.timeout:
      writeJsonApi(res, errorDocument(504, "节点应答超时", reply.error), HTTPStatus.gatewayTimeout);
      break;
    case RequestOutcome.failed:
      if (reply.error.startsWith("unsupported:"))
        writeJsonApi(res, errorDocument(409, "节点不支持该指令", reply.error), HTTPStatus.conflict);
      else if (reply.error.startsWith("bad-request"))
        writeJsonApi(res, errorDocument(400, "请求参数非法", reply.error), HTTPStatus.badRequest);
      else
        writeJsonApi(res, errorDocument(502, "节点应答失败", reply.error, null, serviceFailureMeta(reply.data)),
            HTTPStatus.badGateway);
      break;
    }
  }

  /// 手工启停事件落库：失败不影响动作本身；操作人取当前会话，IP 取 XFF 第一段或直连地址。
  private void recordServerEvent(HTTPServerRequest req, string project, string instance, string action,
      string agentIp, bool ok, string detail) {
    try {
      ProjectContext context;
      if (!findProject(reg, store, project, context))
        return;
      Session userSession;
      if (security !is null)
        userSession = security.contextOf(req).session;
      else
        userSession = sessionOf(req);
      string operatorName;
      string operatorDisplay;
      if (userSession !is null && userSession.principal !is null) {
        operatorName = userSession.principal.name;
        operatorDisplay = userSession.principal.description;
      }
      auto operatorIp = req.headers.get("X-Forwarded-For", "").strip;
      if (operatorIp.length > 0) {
        auto comma = operatorIp.indexOf(",");
        if (comma >= 0)
          operatorIp = operatorIp[0 .. comma].strip;
      } else {
        operatorIp = req.peer;
      }
      Json data = Json.emptyObject;
      data["type"] = Json("server-events");
      Json attrs = Json.emptyObject;
      attrs["instance"] = Json(instance);
      attrs["action"] = Json(action);
      attrs["operator"] = Json(operatorName);
      attrs["operatorName"] = Json(operatorDisplay);
      attrs["operatorIp"] = Json(operatorIp);
      attrs["agentIp"] = Json(agentIp);
      attrs["ok"] = Json(ok);
      attrs["detail"] = Json(detail.length > 1000 ? detail[0 .. 1000] : detail);
      data["attributes"] = attrs;
      Json projectData = Json.emptyObject;
      projectData["type"] = Json("projects");
      projectData["id"] = Json(context.id);
      Json projectRel = Json.emptyObject;
      projectRel["data"] = projectData;
      Json rels = Json.emptyObject;
      rels["project"] = projectRel;
      data["relationships"] = rels;
      Json body = Json.emptyObject;
      body["data"] = data;
      store.create(reg.find("server-events"), body);
    } catch (Exception e) {
      logWarn("Record server event failed: %s", e.msg);
    }
  }

  /// `GET /api/bashub/monitor/agents/{project}/events?instance=&limit=`：手工启停事件，最新在前。
  void agentServiceEvents(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto projectName = req.params.get("project", "");
    ProjectContext context;
    if (!findProject(reg, store, projectName, context)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "project not found: " ~ projectName), HTTPStatus.notFound);
      return;
    }
    int limit = 100;
    try
      limit = req.query.get("limit", "100").to!int;
    catch (Exception e) {
    }
    if (limit < 1)
      limit = 1;
    if (limit > 500)
      limit = 500;
    auto instance = req.query.get("instance", "").strip;
    Query query;
    query.pageSize = cast(size_t) limit;
    query.addFilter("project", context.id);
    if (instance.length > 0)
      query.addFilter("instance", instance);
    query.sorts ~= SortKey("createdAt", true);
    auto document = store.search(reg.find("server-events"), query);
    Json[] items;
    foreach (ref row; document["data"]) {
      auto attrs = row["attributes"];
      Json item = Json.emptyObject;
      item["id"] = row["id"];
      item["instance"] = attrs["instance"];
      item["action"] = attrs["action"];
      item["operator"] = attrs["operator"];
      item["operatorName"] = attrs["operatorName"];
      item["operatorIp"] = attrs["operatorIp"];
      item["agentIp"] = attrs["agentIp"];
      item["ok"] = attrs["ok"];
      item["detail"] = attrs["detail"];
      item["at"] = attrs["createdAt"];
      items ~= item;
    }
    Json doc = Json.emptyObject;
    doc["data"] = Json(items);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// agent 返回的限长排错字段原样挂在 `errors[0].meta`，不把它们拼进 `detail`。
  private Json serviceFailureMeta(Json data) {
    auto meta = Json.emptyObject;
    if (data.type != Json.Type.object)
      return meta;
    foreach (name; ["detail", "logTail", "truncated"]) {
      auto value = data[name];
      if (value.type != Json.Type.undefined)
        meta[name] = value;
    }
    return meta;
  }

  /// `GET /api/bashub/monitor/agents/{project}/log`：向在线 agent 下发 `log:read` 并等待 `result`。
  void agentLog(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    auto instance = req.query.get("instance", "").strip;
    if (!plainName(instance)) {
      writeJsonApi(res, errorDocument(400, "请求参数非法", "instance must be a plain name: " ~ instance, "instance"),
          HTTPStatus.badRequest);
      return;
    }

    long from;
    long to;
    long tail;
    if (!queryLong(req, "from", from) || !queryLong(req, "to", to) || !queryLong(req, "tail", tail)
        || tail < 0) {
      writeJsonApi(res, errorDocument(400, "请求参数非法", "from/to/tail must be integers and tail >= 0"),
          HTTPStatus.badRequest);
      return;
    }

    auto project = req.params.get("project", "");
    auto session = pickAgent(req, res, project);
    if (session is null)
      return;
    auto reply = agents.logRead(project, instance, from, to, LogReadTimeoutSeconds.seconds, tail, session.ip);
    final switch (reply.outcome) {
    case RequestOutcome.ok:
      writeJsonApi(res, reply.data, HTTPStatus.ok);
      break;
    case RequestOutcome.offline:
      writeJsonApi(res, errorDocument(404, "节点不在线", reply.error), HTTPStatus.notFound);
      break;
    case RequestOutcome.timeout:
      writeJsonApi(res, errorDocument(504, "节点应答超时", reply.error), HTTPStatus.gatewayTimeout);
      break;
    case RequestOutcome.failed:
      if (reply.error == "no-log")
        writeJsonApi(res, emptyLogWindow(), HTTPStatus.ok);
      else if (reply.error.startsWith("unsupported:"))
        writeJsonApi(res, errorDocument(409, "节点不支持该指令", reply.error), HTTPStatus.conflict);
      else
        writeJsonApi(res, errorDocument(502, "节点应答失败", reply.error), HTTPStatus.badGateway);
      break;
    }
  }

  /// 实例没有日志文件（未启动过或日志已清理）时返回空窗口，让页面显示“暂无日志”而不是 502。
  private Json emptyLogWindow() {
    Json window = Json.emptyObject;
    window["total"] = Json(0L);
    window["from"] = Json(0L);
    window["to"] = Json(0L);
    window["lines"] = Json.emptyArray;
    window["truncated"] = Json(false);
    return window;
  }

  /// `GET /api/bashub/monitor/agents/{project}/agent-log`：读取 agent 自身 console 日志。
  void agentOwnLog(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    long from;
    long to;
    long tail;
    if (!queryLong(req, "from", from) || !queryLong(req, "to", to) || !queryLong(req, "tail", tail)
        || tail < 0) {
      writeJsonApi(res, errorDocument(400, "请求参数非法", "from/to/tail must be integers and tail >= 0"),
          HTTPStatus.badRequest);
      return;
    }

    auto project = req.params.get("project", "");
    auto session = pickAgent(req, res, project);
    if (session is null)
      return;
    auto reply = agents.agentLog(project, from, to, LogReadTimeoutSeconds.seconds, tail, session.ip);
    final switch (reply.outcome) {
    case RequestOutcome.ok:
      writeJsonApi(res, reply.data, HTTPStatus.ok);
      break;
    case RequestOutcome.offline:
      writeJsonApi(res, errorDocument(404, "节点不在线", reply.error), HTTPStatus.notFound);
      break;
    case RequestOutcome.timeout:
      writeJsonApi(res, errorDocument(504, "节点应答超时", reply.error), HTTPStatus.gatewayTimeout);
      break;
    case RequestOutcome.failed:
      if (reply.error == "no-log")
        writeJsonApi(res, emptyLogWindow(), HTTPStatus.ok);
      else if (reply.error.startsWith("unsupported:"))
        writeJsonApi(res, errorDocument(409, "节点不支持该指令", reply.error), HTTPStatus.conflict);
      else
        writeJsonApi(res, errorDocument(502, "节点应答失败", reply.error), HTTPStatus.badGateway);
      break;
    }
  }

  /// `GET /api/bashub/monitor/agents/{project}/log/follow`：以 SSE 持续跟随实例日志。
  ///
  /// hub 仍按 `log:read` 的区间语义向 agent 拉取：首次取 `tail`，之后从 `上次 to + 1`
  /// 继续；检测到 `total` 回退就重新取尾部并下发 `reset=true`。对浏览器保持一条
  /// `text/event-stream`，每 3 秒轮询一次，空闲时发注释行保活。客户端断开后写流会报错，
  /// 这里直接结束循环，不留后台任务。
  void agentLogFollow(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    auto instance = req.query.get("instance", "").strip;
    if (!plainName(instance)) {
      writeJsonApi(res, errorDocument(400, "请求参数非法", "instance must be a plain name: " ~ instance, "instance"),
          HTTPStatus.badRequest);
      return;
    }

    long from;
    long tail;
    if (!queryLong(req, "from", from) || !queryLong(req, "tail", tail) || from < 0 || tail < 0) {
      writeJsonApi(res, errorDocument(400, "请求参数非法", "from/tail must be integers and >= 0"),
          HTTPStatus.badRequest);
      return;
    }

    auto project = req.params.get("project", "");
    auto session = pickAgent(req, res, project);
    if (session is null)
      return;
    if (!session.supportsPrimitive("log:read")) {
      writeJsonApi(res, errorDocument(409, "节点不支持该指令", "unsupported:log:read"), HTTPStatus.conflict);
      return;
    }

    long cursor = from;
    bool resumed;
    auto lastEventId = req.headers.get("Last-Event-ID", "").strip;
    if (lastEventId.length > 0) {
      try {
        auto eventId = lastEventId.to!long;
        if (eventId >= 0) {
          cursor = eventId + 1;
          resumed = true;
        }
      } catch (ConvException) {
        // 坏的重连头当作首次连接，重新取尾部。
      }
    }

    long tailWindow;
    if (cursor <= 0) {
      tailWindow = tail > 0 ? tail : LogFollowDefaultTail;
      if (tailWindow > LogFollowMaxTail)
        tailWindow = LogFollowMaxTail;
    }
    bool reset = !resumed;

    res.headers["Content-Type"] = "text/event-stream; charset=UTF-8";
    res.headers["Cache-Control"] = "no-cache";
    res.headers["X-Accel-Buffering"] = "no";
    auto sink = res.bodyWriter;

    try {
      sink.write("retry: " ~ (LogFollowIntervalSeconds * 1000).to!string ~ "\n\n");
      writeSseComment(sink, "connected");

      bool first = true;
      long lastTotal = -1;
      while (true) {
        if (!first && !res.connected)
          break;

        auto reply = agents.logRead(project, instance, cursor, 0, LogReadTimeoutSeconds.seconds,
            tailWindow, session.ip);
        if (reply.outcome != RequestOutcome.ok) {
          final switch (reply.outcome) {
          case RequestOutcome.offline:
            writeSseFailure(sink, "offline", reply.error);
            break;
          case RequestOutcome.timeout:
            writeSseFailure(sink, "timeout", reply.error);
            break;
          case RequestOutcome.failed:
            writeSseFailure(sink, "failed", reply.error);
            break;
          case RequestOutcome.ok:
            break;
          }
          break;
        }

        AgentLogWindow window;
        if (!decodeLogWindow(reply.data, window)) {
          writeSseFailure(sink, "bad-result", "agent returned a malformed log window");
          break;
        }

        // total 回退或游标越过文件尾：旧行号已经失效，重新取尾部。下一轮立即读。
        // 重连时 `Last-Event-ID` 可能来自轮转前的旧文件，所以第一轮也要做游标检查。
        bool rotated = cursor > window.total + 1 || (lastTotal >= 0 && window.total < lastTotal);
        if ((!first || resumed) && rotated) {
          cursor = 0;
          tailWindow = LogFollowDefaultTail;
          reset = true;
          lastTotal = -1;
          continue;
        }

        bool changed = (first && !resumed) || reset || window.lines.length > 0
            || (lastTotal >= 0 && window.total != lastTotal);
        if (changed)
          writeSseEvent(sink, "lines", logPayload(window, reset), window.to);
        else
          writeSseComment(sink, "keepalive");
        cursor = window.to + 1;
        if (cursor < 1)
          cursor = 1;
        lastTotal = window.total;
        reset = false;
        tailWindow = 0;
        first = false;

        if (!res.connected)
          break;
        sleep(LogFollowIntervalSeconds.seconds);
      }
    } catch (Exception e) {
      if (res.connected)
        logDebug("log follow %s/%s stopped: %s", project, instance, e.msg);
    }
  }

  /** `GET /api/bashub/ems/sessions`：当前登录用户。
   *
   * 配了 CAS 就从会话 cookie 里取会话（顺带 `access` 一次：续期、判过期）；
   * 没有会话且要鉴权就 401（前端据此跳 CAS），否则给演示用户——见 README 的裁剪清单。
   */
  void currentSession(HTTPServerRequest req, HTTPServerResponse res) {
    SecurityContext context;
    if (security !is null)
      context = security.contextOf(req);
    auto session = security !is null ? context.session : sessionOf(req);
    if (session is null) {
      if (opts.authRequired) {
        if (security !is null)
          security.writeUnauthenticated(req, res);
        else
          writeJsonApi(res, unauthorizedDocument(opts.loginRedirectUrl), HTTPStatus.unauthorized);
        return;
      }
      auto demo = Json.emptyObject;
      demo["code"] = Json("demo");
      demo["name"] = Json("演示用户");
      writeJsonApi(res, demo, HTTPStatus.ok);
      return;
    }
    auto doc = Json.emptyObject;
    doc["code"] = Json(session.principal.name);
    doc["name"] = Json(session.principal.description);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `POST /api/bashub/ems/sessions/logout`：只清本地缓存（scala `SessionWS.logout` 也只 evict，
  /// 不 expire——CAS 那边的会话让它自己按 tti 过期），再让前端去 CAS 登出。
  void logout(HTTPServerRequest req, HTTPServerResponse res) {
    auto doc = Json.emptyObject;
    if (security !is null) {
      doc["logoutUrl"] = Json(security.logout(req, res));
    } else {
      if (sessions !is null) {
        auto sid = sessionIdOf(req);
        if (sid.length > 0)
          sessions.evict(sid);
      }
      doc["logoutUrl"] = Json(cfg.emsBase ~ "/cas/logout");
    }
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/ems/authorizations?checks=/config/webapps:post,/config/artifacts:post`
  ///
  /// 只回答「当前会话在这几项上能不能做」，给手机端决定是否展示写操作；判定直接复用
  /// `HubSecurity.can`（与路由 guard 同一份 `authorize`），因此不会出现「界面说能做、后端 403」
  /// 或反过来的情况。不缓存、不落库，也不枚举整个授权域。
  void authorizations(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;

    string[][] checks;
    foreach (raw; req.query.get("checks", "").split(",")) {
      auto text = raw.strip;
      if (text.length == 0)
        continue;
      auto colon = text.indexOf(':');
      auto resource = colon > 0 ? text[0 .. colon].strip : "";
      auto action = colon > 0 ? text[colon + 1 .. $].strip.toLower : "";
      if (!resource.startsWith("/") || resource.length > 120
          || (action != "get" && action != "post" && action != "put" && action != "patch" && action != "delete")) {
        writeJsonApi(res, errorDocument(400, "请求参数非法",
            "checks must be resource:action, e.g. /config/webapps:post: " ~ text, "checks"),
            HTTPStatus.badRequest);
        return;
      }
      checks ~= [resource, action];
    }
    if (checks.length == 0) {
      writeJsonApi(res, errorDocument(400, "请求参数缺失", "checks is required", "checks"),
          HTTPStatus.badRequest);
      return;
    }
    if (checks.length > MaxAuthorizationChecks) {
      writeJsonApi(res, errorDocument(400, "请求参数过多",
          "at most " ~ MaxAuthorizationChecks.to!string ~ " checks per request", "checks"),
          HTTPStatus.badRequest);
      return;
    }

    bool[] allowed;
    if (security is null) {
      // 未开启登录（预演/本地）：路由本身放行，能力查询也如实回答「可做」。
      allowed.length = checks.length;
      allowed[] = true;
    } else {
      allowed = security.can(req, checks);
    }

    Json[] rows;
    foreach (index, check; checks) {
      auto row = Json.emptyObject;
      row["resource"] = Json(check[0]);
      row["action"] = Json(check[1]);
      row["allowed"] = Json(allowed[index]);
      rows ~= row;
    }
    auto doc = Json.emptyObject;
    doc["checks"] = Json(rows);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// 请求里的会话：从 cookie 取 sid 并 `access` 一次（续期、过期则作废）。
  private Session sessionOf(HTTPServerRequest req) {
    if (sessions is null)
      return null;
    auto sid = sessionIdOf(req);
    if (sid.length == 0)
      return null;
    return sessions.access(sid, nowSeconds());
  }

  private string sessionIdOf(HTTPServerRequest req) {
    return req.cookies.get(cfg.sessionIdName, "");
  }

  private Json requestJson(HTTPServerRequest req, HTTPServerResponse res) {
    Json body;
    try {
      body = req.json;
    } catch (Exception e) {
      body = Json.undefined;
    }
    if (body.type == Json.Type.undefined || body.type == Json.Type.null_) {
      writeJsonApi(res, errorDocument(400, "请求体缺失或非法", "expect a JSON object"), HTTPStatus.badRequest);
      return Json.undefined;
    }
    return body;
  }

  /// `{"ids":["1","2"]}`；非数组返回 null，由调用方转 400。
  private string[] bodyIds(Json body) {
    auto ids = jsonGet(body, "ids");
    if (ids.type != Json.Type.array)
      return null;
    string[] result;
    foreach (ref item; ids) {
      auto id = jsonText(item);
      if (id.length > 0)
        result ~= id;
    }
    return result;
  }

  /** `POST /api/bashub/config/projects/{id}/reset-key`：重置通道凭证。
   *
   * 重置即**吊销**：机器丢了、人走了、配置外泄了，换一个 key 就作废，旧 key 的连接下次握手
   * 就被拒（已经在线的连接要等它自己重连）。返回新 key，前端直接显示给操作者去更新那台机器。
   * 对应 Scala 侧 `ProjectWS.resetKey`。
   */
  void resetKey(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto key = projectKey();
    Row values;
    values["key"] = Json(key);
    if (!store.updateColumns(reg.find("projects"), id, values)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no projects with id " ~ id), HTTPStatus.notFound);
      return;
    }
    ProjectContext project;
    if (findProjectById(reg, store, id, project))
      agents.supersede(attributeText(project.data, "qualifiedName"));
    // 与 Scala 侧同形：扁平的 `{id, key}`，不是 JSON:API 文档
    auto doc = Json.emptyObject;
    doc["id"] = Json(id);
    doc["key"] = Json(key);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `POST /api/bashub/config/webapps/upgrade`：把选中的应用版本提到组件的 `latestVersion`。
  void upgradeWebapps(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    auto ids = bodyIds(body);
    if (ids is null) {
      writeJsonApi(res, errorDocument(400, "请求数据非法", "expect {\"ids\":[...]}", "ids"), HTTPStatus.badRequest);
      return;
    }

    auto webapps = reg.find("webapps");
    auto artifacts = reg.find("artifacts");
    foreach (id; ids) {
      Json webapp;
      if (!store.fetch(webapps, id, Query.init, webapp))
        continue;
      auto relationship = jsonGet(webapp["data"], "relationships");
      auto artifactData = jsonGet(jsonGet(relationship, "artifact"), "data");
      auto artifactId = jsonText(jsonGet(artifactData, "id"));
      if (artifactId.length == 0)
        continue;
      Json artifact;
      if (!store.fetch(artifacts, artifactId, Query.init, artifact))
        continue;
      auto latest = jsonText(jsonGet(artifact["data"]["attributes"], "latestVersion"));
      if (latest.length == 0)
        continue;
      Row values;
      values["version"] = Json(latest);
      store.updateColumns(webapps, id, values);
    }
    writeJsonApi(res, okDocument(), HTTPStatus.ok);
  }

  /// `POST /api/bashub/config/hosts/{id}/adopt-agent`：把在线 Agent 上报的系统现状写入
  /// `hardware`；只回填空的 memory/cores，不覆盖人工配置。
  void adoptHostHardware(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto hosts = reg.find("hosts");
    Json host;
    if (!store.fetch(hosts, id, Query.init, host)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no hosts with id " ~ id), HTTPStatus.notFound);
      return;
    }
    auto data = host["data"];
    auto projectId = relationId(data, "project");
    Json project;
    if (projectId.length == 0 || !store.fetch(reg.find("projects"), projectId, Query.init, project)) {
      writeJsonApi(res, errorDocument(409, "主机缺少 Project", "host has no project"), HTTPStatus.conflict);
      return;
    }
    auto qualifiedName = attributeText(project["data"], "qualifiedName");
    auto ip = attributeText(data, "ip");
    auto session = agents.find(qualifiedName, ip);
    if (session is null) {
      writeJsonApi(res, errorDocument(409, "Agent 不在线",
          "agent offline: " ~ qualifiedName ~ "@" ~ ip), HTTPStatus.conflict);
      return;
    }
    auto report = session.osReport;
    auto os = jsonGet(report, "os");
    auto cpu = jsonGet(report, "cpu");
    auto mem = jsonGet(report, "mem");
    if (os.type != Json.Type.object || cpu.type != Json.Type.object || mem.type != Json.Type.object) {
      writeJsonApi(res, errorDocument(409, "Agent 未上报系统现状",
          "agent has no report:os snapshot; request a report first"), HTTPStatus.conflict);
      return;
    }

    auto hardware = Json.emptyObject;
    hardware["schema"] = Json(1L);
    hardware["source"] = Json("agent");
    if (session.osAt.length > 0)
      hardware["collectedAt"] = Json(session.osAt);
    auto osSnapshot = os;
    if (jsonText(jsonGet(osSnapshot, "prettyName")).length == 0) {
      auto pretty = jsonText(jsonGet(osSnapshot, "name"));
      if (pretty.length > 0)
        osSnapshot["prettyName"] = Json(pretty);
    }
    hardware["os"] = osSnapshot;
    hardware["cpu"] = cpu;
    hardware["mem"] = mem;
    auto disks = jsonGet(report, "disk");
    if (disks.type == Json.Type.array)
      hardware["disks"] = disks;

    Row values;
    values["hardware"] = hardware;
    long currentCores;
    try
      currentCores = attributeText(data, "cores").to!long;
    catch (Exception) {
    }
    auto reportedCores = jsonGet(cpu, "cores");
    if (currentCores <= 0 && (reportedCores.type == Json.Type.int_ || reportedCores.type == Json.Type.bigInt))
      values["cores"] = Json(reportedCores.get!long);

    long currentMemory;
    try
      currentMemory = attributeText(data, "memory").to!long;
    catch (Exception) {
    }
    auto totalBytes = jsonGet(mem, "total");
    if (currentMemory <= 0 && (totalBytes.type == Json.Type.int_ || totalBytes.type == Json.Type.bigInt)) {
      auto gb = (totalBytes.get!long + 1073741823L) / 1073741824L;
      if (gb > 0)
        values["memory"] = Json(gb);
    }
    store.updateColumns(hosts, id, values);
    auto doc = Json.emptyObject;
    doc["hardware"] = hardware;
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/config/hosts/{id}/webapps`：部署到该主机上运行的应用。
  ///
  /// webapp 经 `targets` 指向 server，server 才指向 host；现有查询计划没有 to-many 过滤，
  /// 所以这里先取一页足够大的 webapp，再按 target.host 过滤。控制台的数据量很小。
  void hostWebapps(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    Json host;
    if (!store.fetch(reg.find("hosts"), id, Query.init, host)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no hosts with id " ~ id), HTTPStatus.notFound);
      return;
    }

    auto q = parseQuery(collectParams(req));
    q.pageSize = 100000;
    auto doc = store.search(reg.find("webapps"), q);
    auto filtered = appender!(Json[])();
    auto servers = reg.find("servers");
    foreach (ref webapp; doc["data"]) {
      auto targets = jsonGet(jsonGet(jsonGet(webapp, "relationships"), "targets"), "data");
      if (targets.type != Json.Type.array)
        continue;
      bool deployed = false;
      foreach (ref target; targets) {
        Json server;
        auto serverId = jsonText(jsonGet(target, "id"));
        if (!store.fetch(servers, serverId, Query.init, server))
          continue;
        auto serverRelationships = jsonGet(server["data"], "relationships");
        auto serverHostData = jsonGet(jsonGet(serverRelationships, "host"), "data");
        auto serverHost = jsonText(jsonGet(serverHostData, "id"));
        if (serverHost == id) {
          deployed = true;
          break;
        }
      }
      if (deployed)
        filtered.put(webapp);
    }
    doc["data"] = Json(filtered.data);
    doc["meta"]["page"]["number"] = Json(1L);
    doc["meta"]["page"]["size"] = Json(cast(long) filtered.data.length);
    doc["meta"]["page"]["total"] = Json(cast(long) filtered.data.length);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/config/artifacts/{id}/webapps`：使用该组件部署的应用（原 `ArtifactAction.info`）。
  ///
  /// webapp 到 artifact 是 to-one 关系，直接走查询计划的关系过滤，分页/排序/其他过滤条件都保留。
  void artifactWebapps(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    Json artifact;
    if (!store.fetch(reg.find("artifacts"), id, Query.init, artifact)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no artifacts with id " ~ id), HTTPStatus.notFound);
      return;
    }

    auto q = parseQuery(collectParams(req));
    q.addFilter("artifact", id);
    auto doc = store.search(reg.find("webapps"), q);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/ems/resources/{id}/menus`：引用该资源的菜单（原 `ResourceAction.info`）。
  ///
  /// `menus.resources` 是多对多，当前查询计划不做 to-many 过滤；控制台菜单量小，
  /// 先取全量再由关系行过滤。返回的是本次匹配的完整集合，`meta.page` 同步改为总数。
  void resourceMenus(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    Json resource;
    if (!store.fetch(reg.find("resources"), id, Query.init, resource)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no resources with id " ~ id), HTTPStatus.notFound);
      return;
    }

    auto q = parseQuery(collectParams(req));
    q.pageNumber = 1;
    q.pageSize = 100000;
    auto doc = store.search(reg.find("menus"), q);
    auto filtered = appender!(Json[])();
    foreach (ref menu; doc["data"]) {
      auto resources = jsonGet(jsonGet(jsonGet(menu, "relationships"), "resources"), "data");
      if (resources.type != Json.Type.array)
        continue;
      foreach (ref used; resources) {
        if (jsonText(jsonGet(used, "id")) == id) {
          filtered.put(menu);
          break;
        }
      }
    }
    doc["data"] = Json(filtered.data);
    doc["meta"]["page"]["number"] = Json(1L);
    doc["meta"]["page"]["size"] = Json(cast(long) filtered.data.length);
    doc["meta"]["page"]["total"] = Json(cast(long) filtered.data.length);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `POST /api/bashub/config/artifacts/update-version`：从 Maven Central 刷新所选组件的最新版本。
  void updateArtifactVersions(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    auto ids = bodyIds(body);
    if (ids is null) {
      writeJsonApi(res, errorDocument(400, "请求数据非法", "expect {\"ids\":[...]}", "ids"), HTTPStatus.badRequest);
      return;
    }

    refreshArtifactVersions(reg, store, ids, toDelegate(&mavenMetadata));
    writeJsonApi(res, okDocument(), HTTPStatus.ok);
  }

  /// `GET /api/bashub/config/artifacts/:id/versions`：组件已发布版本（读库里的缓存）。
  ///
  /// 版本列表由周期刷新与手动 `update-version` 写入 `cfg_artifacts.versions`，
  /// 这里只读库、不访问 Maven Central，所以打开部署详情不会再阻塞。
  /// 缓存为空时返回空列表，前端回退到 `latestVersion` 与手工输入。
  void artifactVersions(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    Json artifact;
    if (!store.fetch(reg.find("artifacts"), id, Query.init, artifact)) {
      writeJsonApi(res, errorDocument(404, "记录不存在", "no artifacts with id " ~ id), HTTPStatus.notFound);
      return;
    }
    auto attrs = jsonGet(jsonGet(artifact, "data"), "attributes");
    auto items = appender!(Json[])();
    auto cached = jsonGet(attrs, "versions");
    if (cached.type == Json.Type.array) {
      foreach (i; 0 .. cached.length)
        items.put(Json(jsonText(cached[i])));
    }
    auto doc = Json.emptyObject;
    doc["latest"] = Json(jsonText(jsonGet(attrs, "latestVersion")));
    doc["versions"] = Json(items.data);
    writeJsonApi(res, doc, HTTPStatus.ok);
  }

  /// `GET /api/bashub/ems/menus/export?app={id}`：导出应用的资源与菜单为 XML。
  void exportMenusXml(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    try {
      auto appId = req.query.get("app", "");
      writeJsonApi(res, exportMenus(reg, store, appId), HTTPStatus.ok);
    } catch (MenuXmlException e) {
      writeMenuError(res, e);
    } catch (Exception e) {
      writeJsonApi(res, errorDocument(400, "菜单导出失败", e.msg), HTTPStatus.badRequest);
    }
  }

  /// `POST /api/bashub/ems/menus/import`：multipart 字段 `app` + `menufile`。
  void importMenusXml(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    try {
      auto appId = req.form.get("app", "");
      auto file = "menufile" in req.files;
      if (file is null) {
        writeJsonApi(res, errorDocument(400, "菜单导入失败", "没有发现上传的菜单xml文件"),
            HTTPStatus.badRequest);
        return;
      }
      auto xml = cast(string) read(file.tempPath.toNativeString);
      importMenus(reg, store, appId, xml);
      writeJsonApi(res, okDocument(), HTTPStatus.ok);
    } catch (MenuXmlException e) {
      writeMenuError(res, e);
    } catch (Exception e) {
      writeJsonApi(res, errorDocument(400, "菜单导入失败", e.msg), HTTPStatus.badRequest);
    }
  }

  private void writeMenuError(HTTPServerResponse res, MenuXmlException e) {
    auto status = e.status == 404 ? HTTPStatus.notFound : HTTPStatus.badRequest;
    auto title = e.status == 404 ? "记录不存在" : "菜单数据非法";
    writeJsonApi(res, errorDocument(e.status, title, e.msg), status);
  }

  /// `POST /api/bashub/ems/menus`：菜单保存后按 `indexno` 请求值重排同级节点。
  void createMenu(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      auto position = menuPosition(body, 0);
      setMenuIndex(body, "1");
      linkMenuEntry(body);
      auto doc = store.create(reg.find("menus"), body);
      auto id = jsonText(jsonGet(jsonGet(doc, "data"), "id"));
      moveMenu(id, position);
      Json saved;
      if (!store.fetch(reg.find("menus"), id, Query.init, saved))
        throw new StoreException(null, "created menu cannot be read back: " ~ id);
      writeJsonApi(res, saved, HTTPStatus.created);
    } catch (Exception e) {
      writeHubWriteError(res, e);
    }
  }

  /// `PATCH /api/bashub/ems/menus/{id}`：只有请求里带 `indexno` 时才调整位置。
  void updateMenu(HTTPServerRequest req, HTTPServerResponse res) {
    if (!requireAuth(req, res, opts))
      return;
    auto id = req.params.get("id", "");
    auto body = requestJson(req, res);
    if (body.type == Json.Type.undefined)
      return;
    try {
      Json existing;
      if (!store.fetch(reg.find("menus"), id, Query.init, existing)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no menus with id " ~ id), HTTPStatus.notFound);
        return;
      }
      auto position = hasMenuPosition(body) ? menuPosition(body, 0) : -1;
      if (position > 0)
        setMenuIndex(body, "1");
      linkMenuEntry(body);
      Json updated;
      if (!store.update(reg.find("menus"), id, body, updated)) {
        writeJsonApi(res, errorDocument(404, "记录不存在", "no menus with id " ~ id), HTTPStatus.notFound);
        return;
      }
      if (position > 0)
        moveMenu(id, position);
      else
        propagateDisabled(reg.find("menus"), id);
      Json saved;
      if (!store.fetch(reg.find("menus"), id, Query.init, saved))
        throw new StoreException(null, "updated menu cannot be read back: " ~ id);
      writeJsonApi(res, saved, HTTPStatus.ok);
    } catch (Exception e) {
      writeHubWriteError(res, e);
    }
  }

  private void writeHubWriteError(HTTPServerResponse res, Exception e) {
    if (auto se = cast(StoreException) e) {
      writeJsonApi(res, errorDocument(400, "请求数据非法", se.msg, se.attribute), HTTPStatus.badRequest);
      return;
    }
    if (auto qe = cast(QueryException) e) {
      writeJsonApi(res, errorDocument(400, "查询参数非法", qe.msg, qe.parameter), HTTPStatus.badRequest);
      return;
    }
    writeJsonApi(res, errorDocument(500, "服务内部错误", e.msg), HTTPStatus.internalServerError);
  }

  private long menuPosition(Json body, long fallback) {
    auto attrs = jsonGet(jsonGet(body, "data"), "attributes");
    auto text = jsonText(jsonGet(attrs, "indexno")).strip;
    if (text.length == 0)
      return fallback;
    try {
      return text.to!long;
    } catch (ConvException e) {
      return fallback;
    }
  }

  /// `from` / `to` 缺省为 0（交给 agent 取自己的默认窗口）；有值但不是整数就拒绝。
  private bool queryLong(HTTPServerRequest req, string name, out long value) {
    auto text = req.query.get(name, "").strip;
    value = 0;
    if (text.length == 0)
      return true;
    try {
      value = text.to!long;
      return true;
    } catch (ConvException) {
      return false;
    }
  }

  /// 实例名只能是一层目录名，挡掉控制台借日志接口读任意文件。
  private bool plainName(string name) {
    if (name.length == 0 || name == "." || name == "..")
      return false;
    foreach (ch; name) {
      if (ch == '/' || ch == '\\' || ch == '\0')
        return false;
    }
    return true;
  }

  private bool hasMenuPosition(Json body) {
    auto attrs = jsonGet(jsonGet(body, "data"), "attributes");
    return attrs.type == Json.Type.object && ("indexno" in attrs) !is null;
  }

  private void setMenuIndex(Json body, string value) {
    auto data = jsonGet(body, "data");
    if (data.type != Json.Type.object)
      return;
    auto attrs = jsonGet(data, "attributes");
    if (attrs.type != Json.Type.object) {
      attrs = Json.emptyObject;
      data["attributes"] = attrs;
    }
    attrs["indexno"] = Json(value);
    data["attributes"] = attrs;
    body["data"] = data;
  }

  /// scala MenuWS.afterPopulate：入口资源必须同时出现在 resources 关联里。
  private void linkMenuEntry(Json body) {
    auto data = jsonGet(body, "data");
    auto rels = jsonGet(data, "relationships");
    if (rels.type != Json.Type.object)
      return;
    auto entryRel = jsonGet(rels, "entry");
    auto entryData = entryRel.type == Json.Type.object ? jsonGet(entryRel, "data") : Json.undefined;
    if (entryData.type != Json.Type.object)
      return;
    auto entryId = jsonText(jsonGet(entryData, "id"));
    if (entryId.length == 0)
      return;

    Json[] resources;
    auto resourcesRel = jsonGet(rels, "resources");
    auto resourcesData = resourcesRel.type == Json.Type.object ? jsonGet(resourcesRel, "data") : Json.undefined;
    if (resourcesData.type == Json.Type.array) {
      foreach (ref item; resourcesData)
        resources ~= item;
    }
    foreach (ref item; resources) {
      if (jsonText(jsonGet(item, "id")) == entryId)
        return;
    }
    auto item = Json.emptyObject;
    item["type"] = Json("resources");
    item["id"] = Json(entryId);
    resources ~= item;
    auto relation = Json.emptyObject;
    relation["data"] = Json(resources);
    rels["resources"] = relation;
    data["relationships"] = rels;
    body["data"] = data;
  }

  /// 重排同级节点并把父节点前缀递归应用到子树；与 scala `Hierarchicals.move` 同形。
  private void moveMenu(string id, long requested) {
    auto menus = reg.find("menus");
    Json doc;
    if (!store.fetch(menus, id, Query.init, doc))
      throw new StoreException(null, "menu not found: " ~ id);
    auto data = jsonGet(doc, "data");
    auto appId = relationId(data, "app");
    auto parentId = relationId(data, "parent");
    if (parentId == id)
      throw new StoreException("parent", "菜单不能以自身为父节点");
    if (parentId.length > 0) {
      Json parent;
      if (!store.fetch(menus, parentId, Query.init, parent))
        throw new StoreException("parent", "父菜单不存在: " ~ parentId);
    }

    Row parentValue;
    parentValue["parent"] = parentId.length == 0 ? Json(null) : Json(parentId);
    store.updateColumns(menus, id, parentValue);

    auto q = Query.init;
    q.pageSize = 100000;
    q.addFilter("app", appId);
    q.addFilter("parent", parentId.length == 0 ? "null" : parentId);
    auto siblings = store.search(menus, q);
    string[] ids;
    foreach (ref item; siblings["data"]) {
      auto siblingId = jsonText(jsonGet(item, "id"));
      if (siblingId.length > 0 && siblingId != id)
        ids ~= siblingId;
    }
    long position = requested < 1 ? cast(long) ids.length + 1 : requested;
    if (position > cast(long) ids.length + 1)
      position = cast(long) ids.length + 1;
    auto at = cast(size_t)(position - 1);
    ids = ids[0 .. at] ~ id ~ ids[at .. $];

    string prefix;
    if (parentId.length > 0) {
      Json parent;
      if (store.fetch(menus, parentId, Query.init, parent))
        prefix = jsonText(jsonGet(jsonGet(parent, "data"), "attributes")["indexno"]);
    }
    auto width = ids.length.to!string.length;
    foreach (i, siblingId; ids) {
      auto suffix = leftPad((i + 1).to!string, width);
      auto indexno = prefix.length == 0 ? suffix : prefix ~ "." ~ suffix;
      setIndexno(menus, siblingId, indexno);
      renumberChildren(menus, appId, siblingId);
    }
    propagateDisabled(menus, id);
  }

  private void renumberChildren(const Resource menus, string appId, string parentId) {
    auto q = Query.init;
    q.pageSize = 100000;
    q.addFilter("app", appId);
    q.addFilter("parent", parentId);
    auto children = store.search(menus, q);
    string[] ids;
    foreach (ref item; children["data"])
      ids ~= jsonText(jsonGet(item, "id"));
    Json parent;
    if (!store.fetch(menus, parentId, Query.init, parent))
      return;
    auto prefix = jsonText(jsonGet(jsonGet(parent, "data"), "attributes")["indexno"]);
    auto width = ids.length.to!string.length;
    foreach (i, childId; ids) {
      auto indexno = prefix ~ "." ~ leftPad((i + 1).to!string, width);
      setIndexno(menus, childId, indexno);
      renumberChildren(menus, appId, childId);
    }
  }

  private void setIndexno(const Resource menus, string id, string indexno) {
    Json current;
    if (!store.fetch(menus, id, Query.init, current))
      return;
    auto old = jsonText(jsonGet(jsonGet(current, "data"), "attributes")["indexno"]);
    if (old == indexno)
      return;
    Row value;
    value["indexno"] = Json(indexno);
    store.updateColumns(menus, id, value);
  }

  private void propagateDisabled(const Resource menus, string id) {
    Json doc;
    if (!store.fetch(menus, id, Query.init, doc))
      return;
    auto attrs = jsonGet(jsonGet(doc, "data"), "attributes");
    if (jsonText(jsonGet(attrs, "enabled")) != "false")
      return;
    disableChildren(menus, id);
  }

  private void disableChildren(const Resource menus, string parentId) {
    auto q = Query.init;
    q.pageSize = 100000;
    q.addFilter("parent", parentId);
    auto children = store.search(menus, q);
    foreach (ref item; children["data"]) {
      auto id = jsonText(jsonGet(item, "id"));
      Row value;
      value["enabled"] = Json(false);
      store.updateColumns(menus, id, value);
      disableChildren(menus, id);
    }
  }

  private string relationId(Json data, string attr) {
    auto rels = jsonGet(data, "relationships");
    if (rels.type != Json.Type.object)
      return "";
    auto rel = jsonGet(rels, attr);
    if (rel.type != Json.Type.object)
      return "";
    auto relData = jsonGet(rel, "data");
    if (relData.type != Json.Type.object)
      return "";
    return jsonText(jsonGet(relData, "id"));
  }

  private string leftPad(string text, size_t width) {
    auto sb = appender!string;
    foreach (i; text.length .. width)
      sb.put('0');
    sb.put(text);
    return sb.data;
  }
}

/// 组装 `/api/bashub` 下的路由：按能力域分组，具体端点先注册，其余交给资源名分派。
HTTPServerRequestHandler buildHubRouter(HubConfig cfg, Registry reg, Store store, SessionRepo sessions = null,
    AgentRegistry agents = null, HubSecurity security = null) {
  auto router = new URLRouter("");
  auto api = hubApiPrefixes(cfg.apiPrefix);
  auto opts = RouteOptions(api.root, cfg.authRequired, cfg.emsBase ~ "/cas", cfg.sessionIdName);
  if (security is null && (cfg.authRequired || sessions !is null))
    security = new HubSecurity(cfg, sessions);
  if (security !is null)
    opts.guard = (HTTPServerRequest req, HTTPServerResponse res) => security.guard(req, res);
  auto hub = new HubService(cfg, reg, store, opts, api, sessions, agents, security);

  // config：机器配置分发与配置详情
  router.get(api.config ~ "/:project/server", &hub.projectServer);
  router.get(api.config ~ "/:project/proxy", &hub.projectProxy);
  router.get(api.config ~ "/:project/proxy-bundle", &hub.projectProxyBundle);
  router.get(api.config ~ "/projects/:id/endpoints/:name/certificate", &hub.projectEndpointCertificateInfo);
  router.patch(api.config ~ "/projects/:id/endpoints/:name/certificate", &hub.updateProjectEndpointCertificate);
  router.get(api.config ~ "/:project/proxy/:endpoint", &hub.projectEndpointProxy);
  router.get(api.config ~ "/:project/routes", &hub.projectRoutes);
  router.get(api.config ~ "/:project/endpoints", &hub.projectEndpoints);
  router.get(api.config ~ "/:project/endpoints/:name/certificate", &hub.projectEndpointCertificate);
  router.get(api.config ~ "/:project/endpoints/:name/certificate-key", &hub.projectEndpointCertificateKey);
  router.get(api.config ~ "/:project/setline-manifest", &hub.projectManifest);
  router.get(api.config ~ "/:project/script/:host", &hub.projectHostScript);
  router.get(api.config ~ "/projects/:id/server", &hub.projectServerView);
  router.get(api.config ~ "/projects/:id/proxy", &hub.projectProxyView);
  router.get(api.config ~ "/projects/:id/proxy-map", &hub.projectProxyMapView);
  router.get(api.config ~ "/projects/:id/proxy-state", &hub.projectProxyState);
  router.get(api.config ~ "/projects/:id/proxy-bundle", &hub.projectProxyBundleView);
  router.post(api.config ~ "/projects/:id/proxy/apply", &hub.applyProjectProxy);

  // micdn：下载配置、管理台聚合视图与组件目录
  router.get(api.micdn ~ "/:project/micdn.xml", &hub.projectMicdnXml);
  router.get(api.micdn ~ "/projects/:id/configs/:configId/micdn.xml", &hub.downloadProjectMicdnXml);
  router.post(api.micdn ~ "/projects/:id/configs", &hub.createProjectMicdnConfig);
  router.patch(api.micdn ~ "/projects/:id/configs/:configId", &hub.updateProjectMicdnConfig);
  router.delete_(api.micdn ~ "/projects/:id/configs/:configId", &hub.deleteProjectMicdnConfig);
  router.post(api.micdn ~ "/projects/:id/configs/:configId/reload", &hub.reloadProjectMicdnConfig);
  router.post(api.micdn ~ "/projects/:id/hosts/:host/reload", &hub.reloadProjectMicdnHost);
  router.get(api.micdn ~ "/projects/:id", &hub.projectMicdn);
  router.patch(api.micdn ~ "/projects/:id/settings", &hub.updateProjectMicdnSettings);
  router.post(api.micdn ~ "/projects/:id/reload", &hub.reloadMicdn);
  router.get(api.micdn ~ "/components", &hub.cdnComponents);
  router.get(api.micdn ~ "/components/:id", &hub.cdnComponentDetail);
  router.post(api.micdn ~ "/components", &hub.createCdnComponent);
  router.patch(api.micdn ~ "/components/:id", &hub.updateCdnComponent);
  router.delete_(api.micdn ~ "/components/:id", &hub.deleteCdnComponent);

  // monitor：在线节点、日志与实例启停
  router.get(api.monitor ~ "/agents/summary", &hub.agentSummary);
  router.get(api.monitor ~ "/agents/status", &hub.agentStatus);
  router.get(api.monitor ~ "/agents/:project/endpoints", &hub.agentEndpoints);
  router.get(api.monitor ~ "/agents/:project/history", &hub.agentHistory);
  router.get(api.monitor ~ "/agents/:project/events", &hub.agentServiceEvents);
  router.get(api.monitor ~ "/agents/:project/agent-log", &hub.agentOwnLog);
  router.get(api.monitor ~ "/agents/:project/log/follow", &hub.agentLogFollow);
  router.get(api.monitor ~ "/agents/:project/log", &hub.agentLog);
  router.post(api.monitor ~ "/agents/:project/service/:action", &hub.agentService);
  router.post(api.monitor ~ "/agents/health", &hub.agentHealthAll);
  router.post(api.monitor ~ "/agents/:project/health", &hub.agentHealth);
  router.post(api.monitor ~ "/agents/:project/report", &hub.agentReportNow);
  router.get(api.monitor ~ "/agents/:project/channel", &hub.projectAgents);

  // ems：登录前配置、会话、EMS 菜单与管理台资源
  router.get(api.ems ~ "/configs", &hub.configs);
  router.get(api.ems ~ "/sessions", &hub.currentSession);
  router.post(api.ems ~ "/sessions/logout", &hub.logout);
  // 能力查询：只回当前会话对指定 resource:action 的判定，供前端隐藏无权动作。
  router.get(api.ems ~ "/authorizations", &hub.authorizations);
  router.get(api.ems ~ "/:project/menus/:appName", &hub.projectEmsMenus);
  router.post(api.config ~ "/projects/:id/reset-key", &hub.resetKey);
  router.post(api.config ~ "/webapps/upgrade", &hub.upgradeWebapps);
  router.post(api.config ~ "/artifacts/update-version", &hub.updateArtifactVersions);
  router.post(api.config ~ "/hosts/:id/adopt-agent", &hub.adoptHostHardware);
  router.get(api.config ~ "/hosts/:id/webapps", &hub.hostWebapps);
  router.get(api.config ~ "/artifacts/:id/webapps", &hub.artifactWebapps);
  router.get(api.config ~ "/artifacts/:id/versions", &hub.artifactVersions);
  router.get(api.ems ~ "/resources/:id/menus", &hub.resourceMenus);
  router.get(api.ems ~ "/menus/export", &hub.exportMenusXml);
  router.post(api.ems ~ "/menus/import", &hub.importMenusXml);
  router.post(api.ems ~ "/menus", &hub.createMenu);
  router.patch(api.ems ~ "/menus/:id", &hub.updateMenu);

  // 通用 CRUD 按资源表前缀拆分：ems_ → ems、cfg_ → config；cdn_ 由 Micdn 专用端点处理。
  string[] configResources;
  string[] emsResources;
  foreach (item; reg.all) {
    if (item.path != "cdn-components" && item.path != "micdn-configs"
        && item.path != "micdn-settings") {
      auto group = resourceApiGroup(item);
      if (group == "ems")
        emsResources ~= item.path;
      else if (group == "config")
        configResources ~= item.path;
    }
  }
  auto configOpts = opts;
  configOpts.prefix = api.config;
  (new JsonApiService(reg, store, configOpts, configResources, &hub.configChanged)).register(router);
  auto emsOpts = opts;
  emsOpts.prefix = api.ems;
  (new JsonApiService(reg, store, emsOpts, emsResources)).register(router);
  // `.json` / `.jsonapi` 必须在 match 之前剥掉（见 withFormatSuffix 的注释）
  auto origins = cfg.corsOrigins.dup;
  auto emsHost = hostOfUrl(cfg.emsBase);
  if (emsHost.length > 0 && !origins.canFind(emsHost))
    origins ~= emsHost;
  // CORS/安全头在 suffix 规范化之外，预检请求不会进到 URLRouter
  return withWebAccess(withFormatSuffix(router), origins);
}

/// `https://sas.openurp.net` → `sas.openurp.net`；空串/非法值返回空串。
private string hostOfUrl(string url) {
  auto text = url.strip;
  auto scheme = text.indexOf("://");
  if (scheme >= 0)
    text = text[scheme + 3 .. $];
  auto slash = text.indexOf('/');
  if (slash >= 0)
    text = text[0 .. slash];
  auto colon = text.indexOf(':');
  if (colon >= 0)
    text = text[0 .. colon];
  return text;
}

/// 周期刷新与手动刷新共用：状态非 200 或取不到内容都当作「本次跳过」。
private string mavenMetadata(string url) {
  auto metadata = curlGet(url);
  return metadata.isOk ? cast(string) metadata.body : null;
}

unittest {
  Json makeApp(string uri, string context, string[] urls) {
    Json app = Json.emptyObject;
    app["uri"] = Json(uri);
    app["context"] = Json(context);
    Json[] items;
    foreach (url; urls)
      items ~= Json(url);
    app["urls"] = Json(items);
    return app;
  }

  HubService.ServerPlan plan;
  plan.httpPort = 0;
  HubService.PlannedApp planned;
  planned.uri = "gav://org.example:demo:war:1.0.0";
  planned.context = "/demo";
  planned.urls = ["/demo"];
  plan.apps ~= planned;

  // declared 与期望一致：应用集合、urls 都对；端口 0 时 agent 可能不报 httpPort。
  Json declared = Json.emptyObject;
  declared["webapps"] = Json([makeApp(planned.uri, "/demo", ["/demo"])]);
  assert(HubService.planDelivered(plan, declared));

  // 版本不同即未下发。
  Json old = Json.emptyObject;
  old["webapps"] = Json([makeApp("gav://org.example:demo:war:0.9.0", "/demo", ["/demo"])]);
  assert(!HubService.planDelivered(plan, old));

  // 运行态旧版本：待删除旧 uri + 待加载新 uri。
  Json instance = Json.emptyObject;
  instance["webapps"] = Json([makeApp("gav://org.example:demo:war:0.9.0", "/demo", ["/demo"])]);
  auto diffs = HubService.runningDiffs(plan, instance);
  assert(diffs.length == 2);
  bool sawRemove, sawLoad;
  foreach (ref item; diffs) {
    if (jsonText(item["action"]) == "remove") sawRemove = true;
    if (jsonText(item["action"]) == "load") sawLoad = true;
  }
  assert(sawRemove && sawLoad);

  // 端口不一致单独报 restart。
  HubService.ServerPlan portPlan;
  portPlan.httpPort = 8080;
  portPlan.apps = plan.apps;
  Json running = Json.emptyObject;
  running["webapps"] = Json([makeApp(planned.uri, "/demo", ["/demo"])]);
  running["httpPort"] = Json(8081L);
  auto portDiffs = HubService.runningDiffs(portPlan, running);
  assert(portDiffs.length == 1);
  assert(jsonText(portDiffs[0]["action"]) == "restart");
  assert(jsonText(portDiffs[0]["reason"]) == "port");
}

unittest {
  HubService.ProxyBundleParts parts;
  parts.configPath = "config/haproxy.cfg";
  parts.config = "global";
  parts.certificate = "cert";
  parts.privateKey = "key";
  parts.routeMapFile = "config/bas-routes.map";
  parts.routeMap = "map";
  auto first = HubService.proxyManifest(parts, "haproxy", "default");
  auto again = HubService.proxyManifest(parts, "haproxy", "default");
  assert(first == again);
  parts.config = "global 2";
  assert(HubService.proxyManifest(parts, "haproxy", "default") != first);
}

unittest {
  HubService.ServerPlan[string] plans;
  HubService.ServerPlan tools;
  tools.id = "tools.server1";
  plans[tools.id] = tools;
  assert(HubService.findServerKey(plans, "tools.server1") == "tools.server1");
  assert(HubService.findServerKey(plans, "server1") == "tools.server1");
  assert(HubService.findServerKey(plans, "other.server1") == "");

  HubService.ServerPlan platform;
  platform.id = "platform.server1";
  plans[platform.id] = platform;
  assert(HubService.findServerKey(plans, "server1") == "");
}
