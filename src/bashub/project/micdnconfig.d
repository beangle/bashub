/* Copyright (C) 2026 Beangle
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

module bashub.project.micdnconfig;
/// 以 Project 为中心的 micdn 配置聚合。
///
/// 数据库里只保存三段结构：可复用组件目录、Project 段设置、Project 对组件的绑定。
/// 本模块负责把三者归一、校验并渲染成稳定的 micdn.xml；页面只读写这一个聚合。

import bashub.project.resolver : dataOf, loadAll;

import beangle.commons.xml : escapeXml;
import beangle.data.query : Query;
import beangle.data.resource : Registry, Resource;
import beangle.data.value : Row, jsonGet, jsonText, rowGet;
import beangle.jsonapi.document : attributeStrings, attributeText, relationshipId;
import beangle.jsonapi.store : Store;

import vibe.data.json : Json, parseJson;

import std.algorithm : canFind, sort;
import std.array : appender, split;
import std.conv : ConvException, to;
import std.string : endsWith, indexOf, lastIndexOf, replace, startsWith, strip, toLower;
import std.uuid : randomUUID;

/// 配置或组件不合法。`field` 供 API 的 400 响应定位到具体属性。
class MicdnConfigException : Exception {
  string field;

  this(string field, string msg, string file = __FILE__, size_t line = __LINE__) @safe {
    super(msg, file, line);
    this.field = field;
  }
}

/// 一个绑定到 Project 的组件，已经展开组件规格。
struct BoundComponent {
  string bindingId;
  string componentId;
  string kind;
  string name;
  string mountName;
  Json spec;
}

/// 一个 Micdn 部署配置：按节点 IP 定义，绑定一个或多个 endpoint。
struct MicdnConfigRecord {
  string id;
  string[] hosts;
  string[] endpointIds;
  Json config;
  BoundComponent[] components;
}

/// 渲染一份配置所需的中间状态。
struct MicdnState {
  Json config;
  BoundComponent[] components;
  Json[] catalog;
}

/// 一个 Project 的完整配置视图。
struct MicdnProjectView {
  Json project;
  MicdnConfigRecord[] configs;
  Json[] endpoints;
  Json[] catalog;
  string projectKey;
}

/// 前端/接口使用的空配置。maven/npm/native 固定启用，默认不绑定组件。
Json defaultMicdnConfig() {
  auto root = Json.emptyObject;
  root["listen"] = Json("0.0.0.0:8888");

  auto maven = Json.emptyObject;
  maven["remotes"] = Json.emptyArray;
  maven["snapshotRemote"] = Json("");
  root["maven"] = maven;

  auto npm = Json.emptyObject;
  npm["remotes"] = Json.emptyArray;
  npm["devRemote"] = Json("");
  root["npm"] = npm;

  auto native = Json.emptyObject;
  root["native"] = native;

  auto auth = Json.emptyObject;
  auth["publishKey"] = Json("");
  auth["downloadKey"] = Json("");
  auth["maxSize"] = Json("64M");
  root["auth"] = auth;

  root["static"] = Json.emptyObject;

  auto www = Json.emptyObject;
  root["www"] = www;

  auto blob = Json.emptyObject;
  blob["maxSize"] = Json("100M");
  root["blob"] = blob;
  auto prune = Json.emptyObject;
  prune["at"] = Json("03:30");
  prune["npmDevKeep"] = Json(1);
  prune["mavenSnapshotKeep"] = Json(1);
  root["prune"] = prune;
  return root;
}

/// 把任意输入归一成固定形状；未知字段丢弃，缺失字段补默认值。
Json normalizeMicdnConfig(Json input) {
  auto source = input.type == Json.Type.object ? input : Json.emptyObject;
  auto result = defaultMicdnConfig();
  copyText(source, result, "listen");
  if (field(result, "listen").length == 0)
    result["listen"] = Json("0.0.0.0:8888");

  normalizeMaven(source, result);
  normalizeNpm(source, result);
  normalizeNative(source, result);
  normalizeAuth(source, result);
  normalizeBlob(source, result);
  normalizePrune(source, result);
  return result;
}

/// 合并密钥：请求未出现的 key 沿用旧值；显式空串表示清空。
Json mergeMicdnSecrets(Json input, Json existing) {
  auto result = copyJson(input.type == Json.Type.object ? input : Json.emptyObject);
  auto oldAuth = jsonGet(existing, "auth");
  auto auth = jsonGet(result, "auth");
  if (auth.type != Json.Type.object)
    auth = Json.emptyObject;
  foreach (key; ["publishKey", "downloadKey", "maxSize"]) {
    if (jsonGet(auth, key).type == Json.Type.undefined) {
      auto value = jsonGet(oldAuth, key);
      if (value.type != Json.Type.undefined)
        auth[key] = value;
    }
  }
  result["auth"] = auth;
  return result;
}

/// 校验并返回固定形状的组件规格。
Json normalizeComponentSpec(string kind, Json input) {
  if (kind.length == 0)
    throw new MicdnConfigException("kind", "组件类型不能为空");
  auto spec = input.type == Json.Type.object ? copyJson(input) : Json.emptyObject;
  switch (kind) {
  case "static_bundle":
    auto rawSources = jsonGet(spec, "sources");
    if (rawSources.type != Json.Type.array || rawSources.length == 0)
      throw new MicdnConfigException("spec.sources", "static bundle 至少需要一个来源");
    Json[] sources;
    bool hasDir;
    bool hasArchive;
    foreach (ref item; rawSources) {
      auto source = normalizeSource(item, "spec.sources");
      auto sourceKind = source["kind"].get!string;
      if (sourceKind != "jar" && sourceKind != "npm" && sourceKind != "dir")
        throw new MicdnConfigException("spec.sources.kind",
            "static bundle 来源必须是 jar、npm 或 dir");
      if (sourceKind == "dir")
        hasDir = true;
      else
        hasArchive = true;
      sources ~= source;
    }
    if (hasDir && hasArchive)
      throw new MicdnConfigException("spec.sources", "static bundle 不能混用 dir 与 jar/npm");
    sources.sort!((a, b) => sourceBefore(a, b));
    spec["sources"] = Json(sources);
    return spec;
  case "www_doc":
    auto source = normalizeSource(jsonGet(spec, "source"), "spec.source");
    auto sourceKind = source["kind"].get!string;
    if (sourceKind != "npm" && sourceKind != "zip")
      throw new MicdnConfigException("spec.source.kind", "www doc 的来源必须是 npm 或 zip");
    spec["source"] = source;
    auto tryFile = field(spec, "tryFile");
    if (tryFile.indexOf('/') >= 0 || tryFile.indexOf('\\') >= 0)
      throw new MicdnConfigException("spec.tryFile", "try-file 只能是单个文件名，不能包含路径");
    spec["tryFile"] = Json(tryFile);
    auto autoDeploy = flag(spec, "autoDeploy", false);
    if (autoDeploy && sourceKind != "zip")
      throw new MicdnConfigException("spec.autoDeploy", "只有 zip 来源支持自动部署");
    spec["autoDeploy"] = Json(autoDeploy);
    spec["autoGzip"] = Json(flag(spec, "autoGzip", true));
    return spec;
  default:
    throw new MicdnConfigException("kind", "未知组件类型: " ~ kind);
  }
}

/// 校验组件名称；static 是单段名，www 可以是 `a/b`。
void validateComponentName(string kind, string name) {
  if (name.strip.length == 0)
    throw new MicdnConfigException("name", "组件名称不能为空");
  if (kind == "www_doc")
    validateDocName(name, "name");
  else
    validateSingleName(name, "name");
}

/// 绑定挂载名：static 单段，www 可为多段。
void validateMountName(string kind, string mountName) {
  if (kind == "www_doc")
    validateDocName(mountName, "mountName");
  else
    validateSingleName(mountName, "mountName");
}

/// 读取 Project 的完整 Micdn 聚合。Project 不存在返回 false。
bool loadMicdnProject(Store store, Registry reg, string projectId, out MicdnProjectView view) {
  Json projectDoc;
  if (!store.fetch(reg.find("projects"), projectId, Query.init, projectDoc))
    return false;

  auto catalog = loadAll(store, reg.find("cdn-components"));
  Json[string] catalogById;
  foreach (ref component; catalog) {
    auto id = jsonText(jsonGet(component, "id"));
    if (id.length > 0)
      catalogById[id] = component;
  }

  MicdnConfigRecord[] configs;
  foreach (ref row; loadAll(store, reg.find("micdn-configs"), ["project": projectId]))
    configs ~= configRecord(row, catalogById);
  configs.sort!((a, b) => a.id < b.id);

  auto project = Json.emptyObject;
  auto projectKey = attributeText(projectDoc["data"], "key");
  auto cleanKey = projectKey.strip;
  project["id"] = Json(projectId);
  project["name"] = Json(attributeText(projectDoc["data"], "name"));
  project["qualifiedName"] = Json(attributeText(projectDoc["data"], "qualifiedName"));
  project["title"] = Json(attributeText(projectDoc["data"], "title"));
  auto endpoints = loadAll(store, reg.find("endpoints"), ["project": projectId]);
  project["ip"] = Json(endpoints.length > 0 ? attributeText(endpoints[0], "ips") : "");
  project["keyMasked"] = Json(maskSecret(cleanKey));
  project["keySet"] = Json(cleanKey.length > 0);

  view = MicdnProjectView(project, configs, endpoints, catalog, projectKey);
  return true;
}

/// 读取一份配置及其组件，供 XML 分发与页面聚合共用。
bool loadMicdnState(Store store, Registry reg, string configId, out MicdnState state) {
  Json configDoc;
  if (!store.fetch(reg.find("micdn-configs"), configId, Query.init, configDoc))
    return false;
  auto catalog = loadAll(store, reg.find("cdn-components"));
  Json[string] catalogById;
  foreach (ref component; catalog) {
    auto id = jsonText(jsonGet(component, "id"));
    if (id.length > 0)
      catalogById[id] = component;
  }
  auto attrs = jsonGet(configDoc["data"], "attributes");
  state = MicdnState(normalizeMicdnConfig(jsonGet(attrs, "config")),
      boundComponents(jsonGet(attrs, "components"), catalogById), catalog);
  return true;
}

/// 按 Project 与配置 ID 读取一份配置；项目不匹配视为不存在。
bool loadMicdnConfig(Store store, Registry reg, string projectId, string configId,
    out MicdnConfigRecord record) {
  Json configDoc;
  if (!store.fetch(reg.find("micdn-configs"), configId, Query.init, configDoc))
    return false;
  if (relationshipId(configDoc["data"], "project") != projectId)
    return false;
  auto catalog = loadAll(store, reg.find("cdn-components"));
  Json[string] catalogById;
  foreach (ref component; catalog) {
    auto id = jsonText(jsonGet(component, "id"));
    if (id.length > 0)
      catalogById[id] = component;
  }
  record = configRecord(configDoc["data"], catalogById);
  return true;
}

private MicdnConfigRecord configRecord(Json row, Json[string] catalogById) {
  auto attrs = jsonGet(row, "attributes");
  auto hosts = attributeStrings(row, "hosts");
  hosts.sort!((a, b) => a < b);
  MicdnConfigRecord record;
  record.id = jsonText(jsonGet(row, "id"));
  record.hosts = hosts;
  record.endpointIds = attributeStrings(row, "endpointIds");
  record.config = normalizeMicdnConfig(jsonGet(attrs, "config"));
  record.components = boundComponents(jsonGet(attrs, "components"), catalogById);
  return record;
}

private BoundComponent[] boundComponents(Json bindings, Json[string] byId) {
  BoundComponent[] components;
  if (bindings.type != Json.Type.array)
    return components;
  foreach (ref binding; bindings) {
    auto componentId = binding.type == Json.Type.string
        ? binding.get!string : firstText(binding, "componentId", "component");
    if (componentId.length == 0)
      throw new MicdnConfigException("bindings.componentId", "组件登记缺少 componentId");
    if (auto found = componentId in byId) {
      auto kind = attributeText(*found, "kind");
      auto mountName = attributeText(*found, "mountName");
      if (mountName.length == 0)
        throw new MicdnConfigException("mountName", "组件 " ~ componentId ~ " 缺少挂载名");
      validateMountName(kind, mountName);
      auto spec = normalizeComponentSpec(kind, jsonGet(jsonGet(*found, "attributes"), "spec"));
      components ~= BoundComponent("", componentId, kind, attributeText(*found, "name"),
          mountName, spec);
    } else {
      throw new MicdnConfigException("component", "绑定的组件不存在: " ~ componentId);
    }
  }
  components.sort!((a, b) => a.mountName < b.mountName);
  return components;
}

/// 本地 micdn 的正式版默认上游；由 bashub 写入下发的 micdn.xml，不修改 micdn 代码。
immutable string[] defaultMicdnMavenRemotes = [
  "https://repo1.maven.org/maven2",
  "https://maven.aliyun.com/nexus/content/groups/public"
];

/// NPM 正式版默认上游；第一个是国内镜像，第二个是官方 registry。
immutable string[] defaultMicdnNpmRemotes = [
  "https://registry.npmmirror.com",
  "https://registry.npmjs.org"
];

/// 一份配置的本地 micdn 节点基地址（`http://host:port`），用于下发给 bas 节点的 repo。
/// 没有 hosts 时返回空，表示 server.xml 不为这份配置生成 repo 元素。
string[] micdnServerBases(Json config, string[] hosts) {
  auto listen = field(config, "listen");
  if (listen.length == 0)
    listen = "0.0.0.0:8888";
  auto colon = listen.lastIndexOf(':');
  auto port = colon >= 0 ? listen[colon + 1 .. $].strip : "8888";
  if (port.length == 0)
    port = "8888";

  string[] bases;
  foreach (host; hosts) {
    auto value = host.strip;
    if (value.length == 0 || value == "0.0.0.0" || value == "::")
      continue;
    auto urlHost = value.canFind(':') ? "[" ~ value ~ "]" : value;
    auto base = "http://" ~ urlHost ~ ":" ~ port;
    if (!bases.canFind(base))
      bases ~= base;
  }
  return bases;
}

/// 确保一份配置有 micdn 下载 key；空 key 时生成 `qualifiedName.随机串` 并持久化。
/// 每份配置有自己的 key，server.xml 按节点顺序重复对应 key。
string ensureMicdnDownloadKey(Store store, Registry reg, string configId, string qualifiedName) {
  Json config;
  if (!readMicdnConfig(store, reg, configId, config))
    throw new MicdnConfigException("config", "Micdn 配置不存在: " ~ configId);
  auto key = field(jsonGet(config, "auth"), "downloadKey").strip;
  if (key.length > 0)
    return key;

  auto prefix = qualifiedName.strip;
  if (prefix.length == 0)
    prefix = configId;
  auto random = randomUUID().toString.replace("-", "");
  if (random.length > 16)
    random = random[0 .. 16];
  key = prefix ~ "." ~ random;
  auto auth = jsonGet(config, "auth");
  auth["downloadKey"] = Json(key);
  config["auth"] = auth;
  Row values;
  values["config"] = config;
  store.updateColumns(reg.find("micdn-configs"), configId, values);
  return key;
}

/// 一份配置的 micdn 下载凭证（`<auth download-key>`）；未配置或读取失败时为空。
string micdnDownloadKey(Store store, Registry reg, string configId) {
  Json config;
  if (!readMicdnConfig(store, reg, configId, config))
    return "";
  auto auth = jsonGet(config, "auth");
  return field(auth, "downloadKey").strip;
}

/// 只读取并归一一份 Micdn 配置，不加载组件与绑定。配置不存在返回 false。
bool readMicdnConfig(Store store, Registry reg, string configId, out Json config) {
  config = defaultMicdnConfig();
  Json configDoc;
  if (!store.fetch(reg.find("micdn-configs"), configId, Query.init, configDoc))
    return false;
  auto attrs = jsonGet(jsonGet(configDoc, "data"), "attributes");
  config = normalizeMicdnConfig(jsonGet(attrs, "config"));
  return true;
}

/// 渲染 Project 的 micdn.xml；`projectQualifiedName` / `projectKey` 用于生成唯一的 blob bucket。
/// maskSecrets=true 时只用于页面预览，bucket key 保留首尾各两个字符。
/// `remoteUrl` 由下载请求的 origin 推导，不进入 Project 配置；`upstreamDevToken` / `upstreamSnapshotToken`
/// 来自 bashub 全局配置 `<snapshot download-token>`，不落库、不进 Project 配置；maven/npm 共用。
///
/// 安全边界：令牌会附加到**所有非空的** `<dev>` / `<snapshot>` 上游。配置者必须保证这两个上游
/// 指向中心 micdn（或会补同值鉴权的反代）；不要把外部 registry 配成 dev/snapshot 上游，否则会把
/// 中心读令牌发给外部。
string renderMicdnXml(Json rawConfig, const BoundComponent[] components, string projectQualifiedName,
    string projectKey, bool maskSecrets = false, string remoteUrl = "",
    string upstreamDevToken = "", string upstreamSnapshotToken = "",
    string nativeRemoteDefault = "") {
  auto config = normalizeMicdnConfig(rawConfig);
  validateMicdnConfig(config);
  validateBlobIdentity(projectQualifiedName, projectKey);

  BoundComponent[] staticBundles;
  BoundComponent[] wwwDocs;
  foreach (ref component; components) {
    normalizeComponentSpec(component.kind, component.spec);
    switch (component.kind) {
    case "static_bundle":
      staticBundles ~= component;
      break;
    case "www_doc":
      wwwDocs ~= component;
      break;
    default:
      break;
    }
  }
  staticBundles.sort!((a, b) => nameBefore(a.mountName, b.mountName));
  wwwDocs.sort!((a, b) => nameBefore(a.mountName, b.mountName));

  auto xml = appender!string;
  xml.put(`<?xml version="1.0" encoding="UTF-8"?>`);
  xml.put("\n<micdn");
  putAttr(xml, "listen", field(config, "listen"));
  putAttr(xml, "home", "~");
  putAttr(xml, "log-file", "/var/log/micdn/micdn.log");
  xml.put(">\n");

  auto maven = jsonGet(config, "maven");
  xml.put("  <maven");
    putAttr(xml, "base", defaultRepoBase(config, "/maven"));
    xml.put(">\n");
    auto remotes = textList(jsonGet(maven, "remotes"));
    if (remotes.length == 0)
      remotes = defaultMicdnMavenRemotes.dup;
    foreach (url; remotes) {
      xml.put("    <remote");
      putAttr(xml, "url", url);
      xml.put("/>\n");
    }
    // SNAPSHOT 上游由管理台按当前 origin 写入配置，渲染时直接使用，不在请求时猜测代理地址。
    auto snapshot = field(maven, "snapshotRemote").strip;
    if (snapshot.length > 0) {
      xml.put("    <snapshot");
      putAttr(xml, "remote", snapshot);
      putAttr(xml, "token", maskSecrets && upstreamSnapshotToken.length > 0 ? "********" : upstreamSnapshotToken);
      xml.put("/>\n");
    }
  xml.put("  </maven>\n");

  auto npm = jsonGet(config, "npm");
  xml.put("  <npm");
    putAttr(xml, "base", defaultRepoBase(config, "/npm"));
    xml.put(">\n");
    auto npmRemotes = textList(jsonGet(npm, "remotes"));
    if (npmRemotes.length == 0)
      npmRemotes = defaultMicdnNpmRemotes.dup;
    foreach (url; npmRemotes) {
      xml.put("    <remote");
      putAttr(xml, "url", url);
      xml.put("/>\n");
    }
    auto dev = field(npm, "devRemote");
    if (dev.length > 0) {
      xml.put("    <dev");
      putAttr(xml, "remote", dev);
      putAttr(xml, "token", maskSecrets && upstreamDevToken.length > 0 ? "********" : upstreamDevToken);
      xml.put("/>\n");
    }
  xml.put("  </npm>\n");

  auto nativeCfg = jsonGet(config, "native");
  xml.put("  <native");
    putAttr(xml, "base", defaultRepoBase(config, "/native"));
    if (nativeRemoteDefault.length == 0) {
      xml.put("/>\n");
    } else {
      xml.put(">\n");
      xml.put("    <remote");
      putAttr(xml, "url", nativeRemoteDefault);
      if (upstreamSnapshotToken.length > 0)
        putAttr(xml, "token", maskSecrets ? "********" : upstreamSnapshotToken);
      xml.put("/>\n");
      xml.put("  </native>\n");
    }

  auto auth = jsonGet(config, "auth");
  auto publishKey = field(auth, "publishKey");
  auto downloadKey = field(auth, "downloadKey");
  if (publishKey.length > 0 || downloadKey.length > 0) {
    auto publish = maskSecrets && publishKey.length > 0 ? "********" : publishKey;
    auto download = maskSecrets && downloadKey.length > 0 ? "********" : downloadKey;
    xml.put("  <auth");
    if (publish.length > 0)
      putAttr(xml, "publish-key", publish);
    if (download.length > 0)
      putAttr(xml, "download-key", download);
    putAttr(xml, "max-size", field(auth, "maxSize"));
    xml.put("/>\n");
  }

  auto blob = jsonGet(config, "blob");
  auto key = projectKey.strip;
  if (key.length > 0) {
    xml.put("  <blob");
    putAttr(xml, "base", "~/blob");
    putAttr(xml, "max-size", field(blob, "maxSize"));
    xml.put(">\n");
    xml.put("    <bucket");
    putAttr(xml, "name", projectQualifiedName.strip);
    putAttr(xml, "key", maskSecrets ? maskSecret(key) : key);
    xml.put("/>\n");
    xml.put("  </blob>\n");
  }

  auto staticCfg = jsonGet(config, "static");
  if (staticBundles.length > 0) {
    xml.put("  <static");
    putAttr(xml, "base", defaultRepoBase(config, "/asset"));
    xml.put(">\n");
    foreach (ref bundle; staticBundles) {
      xml.put("    <bundle");
      putAttr(xml, "name", bundle.mountName);
      xml.put(">\n");
      Json[] sources;
      foreach (ref source; jsonGet(bundle.spec, "sources"))
        sources ~= source;
      sources.sort!((a, b) => sourceBefore(a, b));
      foreach (ref source; sources) {
        auto kind = field(source, "kind");
        auto ref_ = field(source, "ref");
        auto inner = field(source, "inner");
        xml.put("      <" ~ kind);
        if (kind == "jar")
          putAttr(xml, "gav", ref_);
        else if (kind == "npm")
          putAttr(xml, "package", ref_);
        else if (kind == "dir")
          putAttr(xml, "location", ref_);
        if (inner.length > 0 && kind != "dir")
          putAttr(xml, "dir", inner);
        xml.put("/>\n");
      }
      xml.put("    </bundle>\n");
    }
    xml.put("  </static>\n");
  }

  auto www = jsonGet(config, "www");
  if (wwwDocs.length > 0) {
    xml.put("  <www");
    putAttr(xml, "base", defaultRepoBase(config, "/www"));
    xml.put(">\n");
    foreach (ref doc; wwwDocs) {
      auto source = jsonGet(doc.spec, "source");
      auto kind = field(source, "kind");
      auto ref_ = field(source, "ref");
      auto inner = field(source, "inner");
      xml.put("    <doc");
      putAttr(xml, "name", doc.mountName);
      if (kind == "npm")
        putAttr(xml, "npm", ref_);
      else
        putAttr(xml, "zip", ref_);
      if (inner.length > 0 && !(kind == "npm" && inner == "dist"))
        putAttr(xml, "inner", inner);
      auto tryFile = field(doc.spec, "tryFile");
      if (tryFile.length > 0)
        putAttr(xml, "try-file", tryFile);
      if (flag(doc.spec, "autoDeploy", false))
        putAttr(xml, "auto-deploy", "true");
      if (!flag(doc.spec, "autoGzip", true))
        putAttr(xml, "auto-gzip", "false");
      xml.put("/>\n");
    }
    xml.put("  </www>\n");
  }

  auto prune = jsonGet(config, "prune");
  if (prune.type == Json.Type.object) {
    xml.put("  <prune");
    putAttr(xml, "at", field(prune, "at").length > 0 ? field(prune, "at") : "03:30");
    putAttr(xml, "npm-dev-keep", to!string(numberField(prune, "npmDevKeep", 1)));
    putAttr(xml, "maven-snapshot-keep", to!string(numberField(prune, "mavenSnapshotKeep", 1)));
    xml.put("/>\n");
  }

  xml.put("</micdn>\n");
  return xml.data;
}

/// 页面聚合：每份配置（脱敏）、绑定、endpoint 与预览 XML，组件目录只返回一次。
Json micdnProjectDocument(const MicdnProjectView view, string remoteUrl = "",
    string upstreamDevToken = "", string upstreamSnapshotToken = "") {
  auto doc = Json.emptyObject;
  doc["project"] = view.project;

  Json[] configs;
  foreach (ref record; view.configs) {
    auto item = Json.emptyObject;
    item["id"] = Json(record.id);
    Json[] hosts;
    foreach (host; record.hosts)
      hosts ~= Json(host);
    item["hosts"] = Json(hosts);
    Json[] endpointIds;
    foreach (endpointId; record.endpointIds)
      endpointIds ~= Json(endpointId);
    item["endpointIds"] = Json(endpointIds);

    Json[] endpoints;
    foreach (ref endpoint; view.endpoints) {
      auto id = jsonText(jsonGet(endpoint, "id"));
      if (!record.endpointIds.canFind(id))
        continue;
      auto summary = Json.emptyObject;
      summary["id"] = Json(id);
      summary["name"] = Json(attributeText(endpoint, "name"));
      summary["domain"] = Json(attributeText(endpoint, "domain"));
      summary["ips"] = Json(attributeText(endpoint, "ips"));
      endpoints ~= summary;
    }
    item["endpoints"] = Json(endpoints);
    item["config"] = sanitizeConfig(record.config);

    Json[] bindings;
    foreach (ref component; record.components) {
      auto binding = Json.emptyObject;
      binding["id"] = Json(component.bindingId);
      binding["componentId"] = Json(component.componentId);
      binding["kind"] = Json(component.kind);
      binding["name"] = Json(component.name);
      binding["mountName"] = Json(component.mountName);
      binding["spec"] = component.spec;
      bindings ~= binding;
    }
    item["bindings"] = Json(bindings);

    auto projectName = jsonText(view.project["qualifiedName"]);
    item["xml"] = Json(renderMicdnXml(record.config, record.components, projectName, view.projectKey,
        true, remoteUrl, upstreamDevToken, upstreamSnapshotToken));
    configs ~= item;
  }
  doc["configs"] = Json(configs);

  Json[] catalog;
  foreach (ref resource; view.catalog)
    catalog ~= plainComponent(resource);
  doc["components"] = Json(catalog);
  return doc;
}

/// 新建一份空配置；hosts 与 endpoint 在编辑页保存时补齐。
string createMicdnConfig(Store store, Registry reg, string projectId, Json body) {
  Json project;
  if (!store.fetch(reg.find("projects"), projectId, Query.init, project))
    throw new MicdnConfigException("project", "Project 不存在: " ~ projectId);

  auto rawConfig = jsonGet(body, "config");
  auto config = normalizeMicdnConfig(rawConfig.type == Json.Type.object ? rawConfig : Json.emptyObject);
  validateMicdnConfig(config);
  validateBlobIdentity(attributeText(project["data"], "qualifiedName"), attributeText(project["data"], "key"));

  Row values;
  values["project"] = Json(projectId);
  values["hosts"] = Json.emptyArray;
  values["endpoint_ids"] = Json.emptyArray;
  values["config"] = config;
  values["components"] = Json.emptyArray;
  return store.insertColumns(reg.find("micdn-configs"), values);
}

/// 保存一份配置。hosts 与 endpointIds 必须显式给出；空数组会在校验阶段被拒绝。
void saveMicdnConfig(Store store, Registry reg, string projectId, string configId, Json body) {
  Json project;
  if (!store.fetch(reg.find("projects"), projectId, Query.init, project))
    throw new MicdnConfigException("project", "Project 不存在: " ~ projectId);

  MicdnConfigRecord old;
  if (!loadMicdnConfig(store, reg, projectId, configId, old))
    throw new MicdnConfigException("config", "Micdn 配置不存在: " ~ configId);

  auto rawConfig = jsonGet(body, "config");
  if (rawConfig.type != Json.Type.object)
    throw new MicdnConfigException("config", "缺少 config 对象");
  auto config = normalizeMicdnConfig(mergeMicdnSecrets(rawConfig, old.config));
  validateMicdnConfig(config);
  validateBlobIdentity(attributeText(project["data"], "qualifiedName"), attributeText(project["data"], "key"));

  auto catalog = loadAll(store, reg.find("cdn-components"));
  auto desired = jsonGet(body, "bindings").type == Json.Type.undefined
      ? old.components : parseBindings(jsonGet(body, "bindings"), catalog);

  auto hosts = normalizeHosts(jsonGet(body, "hosts"), "hosts");
  auto endpointIds = normalizeEndpointIds(jsonGet(body, "endpointIds"), "endpointIds");
  validateBindings(store, reg, projectId, configId, hosts, endpointIds);

  Row values;
  values["hosts"] = stringArrayJson(hosts);
  values["endpoint_ids"] = stringArrayJson(endpointIds);
  values["config"] = config;
  Json[] registered;
  foreach (ref component; desired)
    registered ~= Json(component.componentId);
  values["components"] = Json(registered);
  store.updateColumns(reg.find("micdn-configs"), configId, values);
}

/// 删除一份配置；endpoint 本身保留，只是不再暴露 micdn。
bool deleteMicdnConfig(Store store, Registry reg, string projectId, string configId) {
  MicdnConfigRecord record;
  if (!loadMicdnConfig(store, reg, projectId, configId, record))
    return false;
  return store.removeColumns(reg.find("micdn-configs"), configId);
}

/// 解析并校验组件绑定；与保存同一套规则，供新建/更新复用。
private BoundComponent[] parseBindings(Json rawBindings, Json[] catalog) {
  if (rawBindings.type != Json.Type.array)
    throw new MicdnConfigException("bindings", "bindings 必须是数组");
  Json[string] byId;
  foreach (ref component; catalog) {
    auto id = jsonText(jsonGet(component, "id"));
    if (id.length > 0)
      byId[id] = component;
  }
  BoundComponent[] desired;
  bool[string] componentIds;
  foreach (ref item; rawBindings) {
    auto componentId = firstText(item, "componentId", "component");
    if (componentId.length == 0)
      throw new MicdnConfigException("bindings.componentId", "绑定缺少 componentId");
    if (componentId in componentIds)
      throw new MicdnConfigException("bindings.componentId", "组件重复绑定: " ~ componentId);
    componentIds[componentId] = true;
    auto found = componentId in byId;
    if (found is null)
      throw new MicdnConfigException("bindings.componentId", "组件不存在: " ~ componentId);
    auto kind = attributeText(*found, "kind");
    auto mountName = attributeText(*found, "mountName");
    if (mountName.length == 0)
      throw new MicdnConfigException("bindings.componentId", "组件缺少挂载名: " ~ componentId);
    validateMountName(kind, mountName);
    auto spec = normalizeComponentSpec(kind, jsonGet(jsonGet(*found, "attributes"), "spec"));
    desired ~= BoundComponent("", componentId, kind, attributeText(*found, "name"),
        mountName, spec);
  }
  desired.sort!((a, b) => a.mountName < b.mountName);
  return desired;
}

private string normalizeHost(string text, string fieldName) {
  auto value = text.strip;
  if (value.length == 0)
    throw new MicdnConfigException(fieldName, "host 不能为空");
  if (value == "0.0.0.0" || value == "*" || value == "::" || value.indexOf("/") >= 0
      || value.indexOf(" ") >= 0 || value.indexOf("\t") >= 0)
    throw new MicdnConfigException(fieldName, "host 必须是节点可达地址，不能是通配地址或包含端口/路径");
  if (value.startsWith("[") || value.endsWith("]"))
    throw new MicdnConfigException(fieldName, "host 不需要方括号，IPv6 直接写地址");
  auto firstColon = value.indexOf(':');
  if (firstColon >= 0 && firstColon == value.lastIndexOf(':'))
    throw new MicdnConfigException(fieldName, "host 只写节点地址，端口统一取 micdn.listen");
  return value;
}

private string[] normalizeHosts(Json raw, string fieldName) {
  if (raw.type != Json.Type.array)
    throw new MicdnConfigException(fieldName, "hosts 必须是数组");
  string[] hosts;
  foreach (size_t i, ref item; raw) {
    auto value = normalizeHost(jsonText(item), fieldName ~ "[" ~ i.to!string ~ "]");
    if (hosts.canFind(value))
      throw new MicdnConfigException(fieldName, "host 重复: " ~ value);
    hosts ~= value;
  }
  hosts.sort!((a, b) => a < b);
  return hosts;
}

private string[] normalizeEndpointIds(Json raw, string fieldName) {
  if (raw.type != Json.Type.array)
    throw new MicdnConfigException(fieldName, "endpointIds 必须是数组");
  string[] ids;
  foreach (size_t i, ref item; raw) {
    auto value = jsonText(item).strip;
    if (value.length == 0)
      throw new MicdnConfigException(fieldName ~ "[" ~ i.to!string ~ "]", "endpoint ID 不能为空");
    if (ids.canFind(value))
      throw new MicdnConfigException(fieldName, "endpoint 重复绑定: " ~ value);
    ids ~= value;
  }
  return ids;
}

private void validateBindings(Store store, Registry reg, string projectId, string configId,
    string[] hosts, string[] endpointIds) {
  if (hosts.length == 0)
    throw new MicdnConfigException("hosts", "至少登记一个 Micdn 节点 IP");
  if (endpointIds.length == 0)
    throw new MicdnConfigException("endpointIds", "至少绑定一个 endpoint");

  Json[string] projectEndpoints;
  foreach (ref endpoint; loadAll(store, reg.find("endpoints"), ["project": projectId]))
    projectEndpoints[jsonText(jsonGet(endpoint, "id"))] = endpoint;
  foreach (endpointId; endpointIds) {
    if (endpointId !in projectEndpoints)
      throw new MicdnConfigException("endpointIds", "endpoint 不属于当前 Project: " ~ endpointId);
  }

  foreach (ref other; loadAll(store, reg.find("micdn-configs"), ["project": projectId])) {
    auto otherId = jsonText(jsonGet(other, "id"));
    if (otherId == configId)
      continue;
    foreach (host; attributeStrings(other, "hosts")) {
      if (hosts.canFind(host))
        throw new MicdnConfigException("hosts", "节点 IP 已被配置 " ~ otherId ~ " 使用: " ~ host);
    }
    foreach (endpointId; attributeStrings(other, "endpointIds")) {
      if (endpointIds.canFind(endpointId))
        throw new MicdnConfigException("endpointIds", "endpoint 已被配置 " ~ otherId ~ " 使用: " ~ endpointId);
    }
  }
}

/// 组件的 JSON:API 文档 → 页面使用的扁平静态对象。
Json plainComponent(Json resource) {
  auto attrs = jsonGet(resource, "attributes");
  auto kind = attributeText(resource, "kind");
  auto spec = normalizeComponentSpec(kind, jsonGet(attrs, "spec"));
  auto item = Json.emptyObject;
  item["id"] = jsonText(jsonGet(resource, "id"));
  item["kind"] = Json(kind);
  item["name"] = Json(attributeText(resource, "name"));
  auto mountName = attributeText(resource, "mountName");
  if (mountName.length == 0)
    throw new MicdnConfigException("mountName", "组件 " ~ item["id"].get!string ~ " 缺少挂载名");
  item["mountName"] = Json(mountName);
  item["remark"] = Json(attributeText(resource, "remark"));
  item["spec"] = spec;
  return item;
}

private void normalizeMaven(Json source, ref Json result) {
  auto section = objectAt(source, "maven");
  auto target = jsonGet(result, "maven");
  target["remotes"] = stringArrayJson(normalizeRemotes(jsonGet(section, "remotes")));
  target["snapshotRemote"] = Json(stripTrailingSlash(field(section, "snapshotRemote")));
  result["maven"] = target;
}

private void normalizeNpm(Json source, ref Json result) {
  auto section = objectAt(source, "npm");
  auto target = jsonGet(result, "npm");
  target["remotes"] = stringArrayJson(normalizeRemotes(jsonGet(section, "remotes")));
  target["devRemote"] = Json(stripTrailingSlash(field(section, "devRemote")));
  result["npm"] = target;
}

private void normalizeNative(Json source, ref Json result) {
  auto section = objectAt(source, "native");
  auto target = jsonGet(result, "native");
  result["native"] = target;
}

private void normalizeAuth(Json source, ref Json result) {
  auto section = objectAt(source, "auth");
  auto target = jsonGet(result, "auth");
  target["publishKey"] = Json(field(section, "publishKey"));
  target["downloadKey"] = Json(field(section, "downloadKey"));
  auto maxSize = field(section, "maxSize");
  target["maxSize"] = Json(maxSize.length > 0 ? maxSize : "64M");
  result["auth"] = target;
}

private void normalizeRepoSection(Json source, ref Json result, string name) {
  auto target = jsonGet(result, name);
  target["base"] = Json(field(objectAt(source, name), "base"));
  result[name] = target;
}

/// `<prune at="03:30" npm-dev-keep="1" maven-snapshot-keep="1"/>`：客户 micdn 的定时清理策略。
private void normalizePrune(Json source, ref Json result) {
  auto section = objectAt(source, "prune");
  auto target = jsonGet(result, "prune");
  auto at = field(section, "at");
  target["at"] = Json(at.length > 0 ? at : "03:30");
  auto npmKeep = numberField(section, "npmDevKeep", 1);
  target["npmDevKeep"] = Json(cast(int)(npmKeep > 0 ? npmKeep : 1));
  auto mavenKeep = numberField(section, "mavenSnapshotKeep", 1);
  target["mavenSnapshotKeep"] = Json(cast(int)(mavenKeep > 0 ? mavenKeep : 1));
  result["prune"] = target;
}

private void normalizeBlob(Json source, ref Json result) {
  auto section = objectAt(source, "blob");
  auto target = jsonGet(result, "blob");
  auto maxSize = field(section, "maxSize");
  target["maxSize"] = Json(maxSize.length > 0 ? maxSize : "100M");
  result["blob"] = target;
}

private Json normalizeSource(Json source, string fieldName) {
  if (source.type != Json.Type.object)
    throw new MicdnConfigException(fieldName, "来源必须是对象");
  auto kind = field(source, "kind").toLower;
  if (kind != "jar" && kind != "npm" && kind != "dir" && kind != "zip")
    throw new MicdnConfigException(fieldName ~ ".kind", "未知来源类型: " ~ kind);
  auto ref_ = field(source, "ref");
  if (ref_.length == 0)
    throw new MicdnConfigException(fieldName ~ ".ref", "来源缺少 ref");
  auto inner = stripLeadingSlash(field(source, "inner"));
  validateInner(inner, fieldName ~ ".inner");
  if (kind == "jar" && !validGav(ref_))
    throw new MicdnConfigException(fieldName ~ ".ref", "jar 必须使用 groupId:artifactId:version");
  if (kind == "dir" && inner.length > 0)
    throw new MicdnConfigException(fieldName ~ ".inner", "dir 来源不支持 inner");
  auto result = Json.emptyObject;
  result["kind"] = Json(kind);
  result["ref"] = Json(ref_);
  result["inner"] = Json(inner);
  return result;
}

private void validateMicdnConfig(Json config) {
  auto listen = field(config, "listen");
  auto colon = listen.lastIndexOf(':');
  if (colon <= 0) {
    throw new MicdnConfigException("listen", "listen 必须是 host:port");
  }
  try {
    auto port = listen[colon + 1 .. $].to!ushort;
    if (port == 0)
      throw new MicdnConfigException("listen", "listen 端口必须在 1-65535 之间");
  } catch (ConvException e) {
    throw new MicdnConfigException("listen", "listen 端口必须是数字");
  }

  auto maven = jsonGet(config, "maven");
  defaultRepoBase(config, "/maven");
  validateRemotes(jsonGet(maven, "remotes"), "maven.remotes");
  auto npm = jsonGet(config, "npm");
  defaultRepoBase(config, "/npm");
  validateRemotes(jsonGet(npm, "remotes"), "npm.remotes");
  defaultRepoBase(config, "/native");

  auto auth = jsonGet(config, "auth");
  validateSize(field(auth, "maxSize"), "auth.maxSize");
  auto blob = jsonGet(config, "blob");
  validateSize(field(blob, "maxSize"), "blob.maxSize");
}

/// Blob 的 bucket 身份固定来自 Project：名称取 `project.qualifiedName`，密钥取 `project.key`。
/// 没有 key 时不生成 Blob；有 key 时 qualifiedName 必须能作为 bucket 名。
private void validateBlobIdentity(string projectQualifiedName, string projectKey) {
  if (projectKey.strip.length == 0)
    return;
  validateSingleName(projectQualifiedName.strip, "project.qualifiedName");
}

/** maven/npm/native 的存储目录固定为 `~/<sub>`，不读取配置里的 base。 */
private string defaultRepoBase(Json config, string defaultSubDir) {
  return "~" ~ defaultSubDir;
}


private Json sanitizeConfig(Json config) {
  auto result = copyJson(config);
  auto auth = jsonGet(result, "auth");
  auto publishSet = field(auth, "publishKey").length > 0;
  auto downloadSet = field(auth, "downloadKey").length > 0;
  auto clean = Json.emptyObject;
  clean["maxSize"] = jsonGet(auth, "maxSize");
  clean["publishKeySet"] = Json(publishSet);
  clean["downloadKeySet"] = Json(downloadSet);
  result["auth"] = clean;
  return result;
}

private void validateRemotes(Json remotes, string fieldName) {
  foreach (url; textList(remotes)) {
    if (url.indexOf("://") <= 0)
      throw new MicdnConfigException(fieldName, "上游地址必须是完整 URL: " ~ url);
  }
}

private void validateSize(string text, string fieldName) {
  if (text.length == 0)
    throw new MicdnConfigException(fieldName, "大小不能为空");
  auto value = text.toLower;
  if (value[$ - 1] == 'm' || value[$ - 1] == 'g')
    value = value[0 .. $ - 1];
  if (value.length == 0)
    throw new MicdnConfigException(fieldName, "大小格式应为 64M、1G 或字节数");
  foreach (c; value) {
    if (c < '0' || c > '9')
      throw new MicdnConfigException(fieldName, "大小格式应为 64M、1G 或字节数");
  }
}

private string[] normalizeRemotes(Json value) {
  string[] result;
  foreach (url; textList(value)) {
    auto clean = stripTrailingSlash(url.strip);
    if (clean.length > 0)
      result ~= clean;
  }
  return result;
}

private string[] textList(Json value) {
  string[] result;
  if (value.type == Json.Type.array) {
    foreach (ref item; value) {
      auto text = jsonText(item).strip;
      if (text.length > 0)
        result ~= text;
    }
  } else if (value.type == Json.Type.string) {
    foreach (line; split(value.get!string, '\n')) {
      auto text = line.strip;
      if (text.length > 0)
        result ~= text;
    }
  }
  return result;
}



/// Static bundle 与来源都使用固定排序，避免绑定表顺序或 JSON 数组顺序影响最终 XML。
private bool nameBefore(string left, string right) {
  auto leftLower = left.toLower;
  auto rightLower = right.toLower;
  return leftLower == rightLower ? left < right : leftLower < rightLower;
}

private int providerRank(string provider) {
  switch (provider) {
  case "jar":
    return 0;
  case "npm":
    return 1;
  case "dir":
    return 2;
  default:
    return 3;
  }
}

private bool sourceBefore(Json left, Json right) {
  auto leftProvider = field(left, "kind");
  auto rightProvider = field(right, "kind");
  auto leftRank = providerRank(leftProvider);
  auto rightRank = providerRank(rightProvider);
  if (leftRank != rightRank)
    return leftRank < rightRank;
  if (leftProvider != rightProvider)
    return leftProvider < rightProvider;
  auto leftRef = field(left, "ref");
  auto rightRef = field(right, "ref");
  if (leftRef != rightRef)
    return leftRef < rightRef;
  return field(left, "inner") < field(right, "inner");
}

/// 中间固定两个星号，保留首尾各两个字符，供页面与 XML 预览确认密钥已设置。
string maskSecret(string value) {
  if (value.length == 0)
    return "";
  if (value.length < 8)
    return "**";
  return value[0 .. 2] ~ "**" ~ value[$ - 2 .. $];
}

private Json objectAt(Json source, string name) {
  auto value = jsonGet(source, name);
  return value.type == Json.Type.object ? value : Json.emptyObject;
}

private void copyText(Json source, ref Json target, string key) {
  if (jsonGet(source, key).type != Json.Type.undefined)
    target[key] = Json(field(source, key));
}

private string field(Json obj, string key) {
  return jsonText(jsonGet(obj, key)).strip;
}

private string firstText(Json obj, string first, string second) {
  auto value = field(obj, first);
  return value.length > 0 ? value : field(obj, second);
}

private long numberField(Json obj, string key, long fallback) {
  auto value = jsonGet(obj, key);
  if (value.type == Json.Type.int_)
    return value.get!long;
  try {
    return field(obj, key).to!long;
  } catch (ConvException e) {
    return fallback;
  }
}

private bool flag(Json obj, string key, bool fallback) {
  auto value = jsonGet(obj, key);
  if (value.type == Json.Type.bool_)
    return value.get!bool;
  auto text = jsonText(value).toLower;
  if (text == "true" || text == "1" || text == "yes")
    return true;
  if (text == "false" || text == "0" || text == "no")
    return false;
  return fallback;
}

private Json copyJson(Json value) {
  auto text = value.toString;
  return parseJson(text);
}

private Json stringArrayJson(const string[] values) {
  Json[] items;
  foreach (value; values)
    items ~= Json(value);
  return Json(items);
}

private string stripTrailingSlash(string text) {
  while (text.length > 1 && text[$ - 1] == '/')
    text = text[0 .. $ - 1];
  return text;
}

private string stripLeadingSlash(string text) {
  while (text.length > 0 && text[0] == '/')
    text = text[1 .. $];
  return text;
}

private bool validGav(string gav) {
  auto parts = split(gav, ':');
  if (parts.length != 3)
    return false;
  foreach (part; parts) {
    if (part.length == 0)
      return false;
  }
  return true;
}

private void validateSingleName(string name, string fieldName) {
  if (name.length == 0 || name == "." || name == ".."
      || name.indexOf('/') >= 0 || name.indexOf('\\') >= 0)
    throw new MicdnConfigException(fieldName, "名称必须是非空单段路径");
}

private void validateDocName(string name, string fieldName) {
  if (name.length == 0 || name[0] == '/' || name[$ - 1] == '/')
    throw new MicdnConfigException(fieldName, "文档名不能以 / 开头或结尾");
  foreach (part; split(name, '/')) {
    if (part.length == 0 || part == "." || part == "..")
      throw new MicdnConfigException(fieldName, "文档名不能包含空段、. 或 ..");
  }
}

private void validateInner(string inner, string fieldName) {
  if (inner.length == 0)
    return;
  foreach (part; split(inner, '/')) {
    if (part.length == 0 || part == "." || part == "..")
      throw new MicdnConfigException(fieldName, "inner 不能包含空段、. 或 ..");
  }
}

private void putAttr(T)(ref T xml, string name, string value) {
  if (value.length == 0)
    return;
  xml.put(" ");
  xml.put(name);
  xml.put(`="`);
  xml.put(escapeXml(value));
  xml.put(`"`);
}
