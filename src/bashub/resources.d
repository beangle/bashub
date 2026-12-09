/* Copyright (C) 2026 Beangle
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

module bashub.resources;
/// BAS 控制台的资源定义：JSON:API 的「资源 → 表/列/关系」只有这一处真相。
/// 表名/列名/属性名全部写死，没有运行期反射；加一个资源只是在这里加一条 `Resource`，路由不用改。

import beangle.data.resource : Column, Derived, Kind, ManyRelation, Registry, Relation, Resource, ValueList;

import std.string : endsWith;

/// 管理台资源：与前端 `packages/web/src/resources/index.ts` 及 `db/postgresql/db.xml` 对齐。
/// 自定义动作（版本刷新、菜单导入导出、静态包 gav/location 拆分）仍由应用端点承担。
Registry hubRegistry() {
  auto items = [
    Resource(
      "organizations", "organizations", "bas.cfg_organizations", "id",
      [
        Column("name", "name", Kind.text),
        Column("title", "title", Kind.text),
        Column("short_title", "shortTitle", Kind.text),
        Column("logo_url", "logoUrl", Kind.text),
      ],
      [], [],
      "name"),
    Resource(
      "platforms", "platforms", "bas.cfg_platforms", "id",
      [
        Column("name", "name", Kind.text),
        Column("major_version", "majorVersion", Kind.text),
        Column("fonticon", "fonticon", Kind.text),
      ],
      [], [],
      "name"),
    Resource(
      "projects", "projects", "bas.cfg_projects", "id",
      [
        Column("name", "name", Kind.text),
        Column("title", "title", Kind.text),
        Column("bas_version", "basVersion", Kind.text),
        Column("agent_listen_port", "agentListenPort", Kind.number),
        Column("local_repo", "localRepo", Kind.text),
        Column("key", "key", Kind.text, true, "\"key\""),
      ],
      [Relation("org", "org_id", "organizations")],
      [
        Derived("qualifiedName", ["org"], "{org.name}.{name}"),
        Derived("qualifiedTitle", ["org"], "{org.shortTitle}{title}"),
      ],
      "name",
      []),
    /// 代理 endpoint 与 project 1:1；IP 是代理机的内部地址。
    /// 代理 endpoint：同一 project 下 name/domain 唯一；ips 是代理机内网地址列表。
    Resource(
      "endpoints", "endpoints", "bas.cfg_endpoints", "id",
      [
        Column("name", "name", Kind.text),
        Column("ips", "ips", Kind.text),
        Column("domain", "domain", Kind.text),
        Column("force_https", "forceHttps", Kind.boolean),
        Column("engine", "engine", Kind.text),
        Column("certificate", "certificate", Kind.text),
        Column("certificate_not_after", "certificateNotAfter", Kind.text),
        Column("http_port", "httpPort", Kind.number),
        Column("https_port", "httpsPort", Kind.number),
        Column("enable_https", "enableHttps", Kind.boolean),
        Column("maxconn", "maxconn", Kind.number),
        Column("ssl_ciphers", "sslCiphers", Kind.text),
        Column("ssl_protocols", "sslProtocols", Kind.text),
        Column("proxy_applied", "proxyApplied", Kind.jsonDocument),
      ],
      [Relation("project", "project_id", "projects")],
      [],
      "name"),
    Resource(
      "engines", "engines", "bas.cfg_engines", "id",
      [
        Column("name", "name", Kind.text),
        Column("typ", "typ", Kind.text),
        Column("version", "version", Kind.text),
        Column("remark", "remark", Kind.text),
        Column("jsp_support", "jspSupport", Kind.boolean),
        Column("websocket_support", "websocketSupport", Kind.boolean),
        Column("listeners", "listeners", Kind.jsonDocument),
        Column("jars", "jars", Kind.jsonDocument),
      ],
      [],
      [],
      "name"),
    Resource(
      "farms", "farms", "bas.cfg_farms", "id",
      [
        Column("name", "name", Kind.text),
        Column("max_heap_size", "maxHeapSize", Kind.number),
        Column("server_options", "serverOptions", Kind.text),
        Column("proxy_options", "proxyOptions", Kind.text),
      ],
      [
        Relation("engine", "engine_id", "engines"),
        Relation("project", "project_id", "projects"),
      ],
      [],
      "name",
      [],
      [
        ManyRelation("servers", "servers", "bas.cfg_servers", "farm_id", "id", false),
      ]),
    Resource(
      "servers", "servers", "bas.cfg_servers", "id",
      [
        Column("name", "name", Kind.text),
        Column("http_port", "httpPort", Kind.number),
        Column("max_heap_size", "maxHeapSize", Kind.number),
        Column("proxy_options", "proxyOptions", Kind.text),
        Column("auto_start", "autoStart", Kind.boolean),
        Column("wait_for", "waitFor", Kind.text),
      ],
      [
        Relation("farm", "farm_id", "farms"),
        Relation("host", "host_id", "hosts"),
      ],
      [
        Derived("qualifiedName", ["farm"], "{farm.name}.{name}"),
        Derived("hostIp", ["host"], "{host.ip}"),
        Derived("displayName", ["farm", "host"], "{farm.name}.{name} ({host.ip})"),
      ],
      "name"),
    Resource(
      "hosts", "hosts", "bas.cfg_hosts", "id",
      [
        Column("name", "name", Kind.text),
        Column("ip", "ip", Kind.text),
        Column("memory", "memory", Kind.number),
        Column("cores", "cores", Kind.number),
        Column("hardware", "hardware", Kind.jsonDocument, false),
        Column("agent_group", "agentGroup", Kind.text),
        Column("feature_ids", "featureIds", Kind.jsonDocument),
      ],
      [
        Relation("project", "project_id", "projects"),
        Relation("platform", "platform_id", "platforms"),
      ],
      [],
      "name"),
    // 只给 store.create/search 用；表前缀 mon_ 不属于 config/ems 能力域，不暴露通用 CRUD。
    Resource(
      "server-events", "serverEvents", "bas.mon_server_events", "id",
      [
        Column("instance", "instance", Kind.text),
        Column("action", "action", Kind.text),
        Column("operator", "operator", Kind.text),
        Column("operator_name", "operatorName", Kind.text),
        Column("operator_ip", "operatorIp", Kind.text),
        Column("agent_ip", "agentIp", Kind.text),
        Column("ok", "ok", Kind.boolean),
        Column("detail", "detail", Kind.text),
        Column("created_at", "createdAt", Kind.text),
      ],
      [Relation("project", "project_id", "projects")],
      [], "",
      [], [], "", ["instance", "action", "ok"]),
    Resource(
      "artifacts", "artifacts", "bas.cfg_artifacts", "id",
      [
        Column("artifact_id", "artifactId", Kind.text),
        Column("classifier", "classifier", Kind.text),
        Column("context_path", "contextPath", Kind.text),
        Column("description", "description", Kind.text),
        Column("group_id", "groupId", Kind.text),
        Column("latest_version", "latestVersion", Kind.text),
        Column("versions", "versions", Kind.jsonArray),
        Column("packaging", "packaging", Kind.text),
        Column("exec", "exec", Kind.text),
        Column("title", "title", Kind.text),
        Column("arch", "arch", Kind.number),
        Column("jsp_support", "jspSupport", Kind.boolean),
        Column("resolve_support", "resolveSupport", Kind.boolean),
        Column("websocket_support", "websocketSupport", Kind.boolean),
      ],
      [Relation("project", "project_id", "projects")],
      [],
      "artifact_id"),
    Resource(
      "webapps", "webapps", "bas.cfg_webapps", "id",
      [
        Column("version", "version", Kind.text),
        Column("context_path", "contextPath", Kind.text),
        Column("enabled", "enabled", Kind.boolean),
        Column("urls", "urls", Kind.jsonArray),
        Column("unpack", "unpack", Kind.boolean),
        Column("libs", "libs", Kind.text),
      ],
      [
        Relation("artifact", "artifact_id", "artifacts"),
        Relation("project", "project_id", "projects"),
      ],
      [],
      "context_path",
      [],
      [ManyRelation("targets", "servers", "bas.cfg_webapps_targets", "webapp_id", "server_id"),
       ManyRelation("endpoints", "endpoints", "bas.cfg_webapps_endpoints", "webapp_id", "endpoint_id")]),
    Resource(
      "external-routes", "externalRoutes", "bas.cfg_external_routes", "id",
      [
        Column("path", "path", Kind.text),
        Column("target", "target", Kind.text),
        Column("description", "description", Kind.text),
        Column("enabled", "enabled", Kind.boolean),
      ],
      [
        Relation("project", "project_id", "projects"),
        Relation("endpoint", "endpoint_id", "endpoints"),
      ],
      [],
      "path"),
    Resource(
      "platform-features", "platformFeatures", "bas.cfg_platform_features", "id",
      [
        Column("name", "name", Kind.text),
        Column("version", "version", Kind.text),
        Column("logo", "logo", Kind.text),
        Column("description", "description", Kind.text),
        Column("dependencies", "dependencies", Kind.jsonDocument),
      ],
      [],
      [],
      "name"),
    Resource(
      "platform-feature-scripts", "platformFeatureScripts", "bas.cfg_platform_feature_scripts", "id",
      [Column("scripts", "scripts", Kind.text)],
      [
        Relation("feature", "feature_id", "platform-features"),
        Relation("platform", "platform_id", "platforms"),
      ],
      [],
      "id"),
    Resource(
      "app-groups", "appGroups", "bas.ems_app_groups", "id",
      [
        Column("name", "name", Kind.text),
        Column("title", "title", Kind.text),
      ],
      [], [], "name"),
    // 应用与应用分组使用 EMS 表前缀，因此通用 CRUD 也挂在 ems 能力域。
    Resource(
      "apps", "apps", "bas.ems_apps", "id",
      [
        Column("artifact_id", "artifactId", Kind.text),
        Column("name", "name", Kind.text),
        Column("title", "title", Kind.text),
        Column("services", "services", Kind.text),
      ],
      [Relation("group", "group_id", "app-groups")],
      [Derived("qualifiedTitle", ["group"], "{group.title}.{title}")],
      "name"),
    Resource(
      "channels", "channels", "bas.ems_channels", "id",
      [
        Column("base", "base", Kind.text),
        Column("channel_type", "channelType", Kind.text),
        Column("embed_mode", "embedMode", Kind.text),
        Column("enabled", "enabled", Kind.boolean),
      ],
      [Relation("app", "app_id", "apps")],
      [],
      "base"),
    Resource(
      "resources", "resources", "bas.ems_resources", "id",
      [
        Column("name", "name", Kind.text),
        Column("title", "title", Kind.text),
        Column("scope", "scope", Kind.number, true, "\"scope\"", ["Public", "Protected", "Private"]),
        Column("actions", "actions", Kind.text),
        Column("enabled", "enabled", Kind.boolean),
        Column("remark", "remark", Kind.text),
      ],
      [Relation("app", "app_id", "apps")],
      [],
      "name"),
    Resource(
      "menus", "menus", "bas.ems_menus", "id",
      [
        Column("name", "name", Kind.text),
        Column("en_name", "enName", Kind.text),
        Column("indexno", "indexno", Kind.text),
        Column("fonticon", "fonticon", Kind.text),
        Column("params", "params", Kind.text),
        Column("enabled", "enabled", Kind.boolean),
        Column("remark", "remark", Kind.text),
      ],
      [
        Relation("app", "app_id", "apps"),
        Relation("parent", "parent_id", "menus"),
        Relation("entry", "entry_id", "resources"),
      ],
      [Derived("entryUrl", ["entry"], "{entry.name}?{params}")],
      "indexno",
      [],
      [ManyRelation("resources", "resources", "bas.ems_menus_resources", "menu_id", "resource_id")]),
    Resource(
      "cdn-components", "cdnComponents", "bas.cdn_components", "id",
      [
        Column("kind", "kind", Kind.text),
        Column("name", "name", Kind.text),
        Column("mount_name", "mountName", Kind.text),
        Column("remark", "remark", Kind.text),
        Column("spec", "spec", Kind.jsonDocument),
      ],
      [],
      [],
      "name"),
    Resource(
      "micdn-configs", "micdnConfigs", "bas.cfg_micdn_configs", "id",
      [Column("hosts", "hosts", Kind.jsonArray),
       Column("endpoint_ids", "endpointIds", Kind.jsonArray),
       Column("config", "config", Kind.jsonDocument),
       Column("components", "components", Kind.jsonDocument)],
      [Relation("project", "project_id", "projects")],
      [],
      "id"),
    Resource(
      "micdn-settings", "micdnSettings", "bas.cfg_micdn_settings", "project_id",
      [Column("config", "config", Kind.jsonDocument)],
      [],
      [],
      "project_id"),
  ];
  foreach (ref item; items) {
    item.entityAlias = aliasOf(item.path);
    item.required = requiredOf(item.path);
  }
  return new Registry(items);
}

/// 与前端 `packages/web/src/resources/index.ts` 的 `required: true` 对齐。
private string[] requiredOf(string path) {
  switch (path) {
  case "organizations":
    return ["name", "title"];
  case "platforms":
    return ["name"];
  case "projects":
    return ["name", "title", "basVersion"];
  case "endpoints":
    return ["project", "name", "ips", "engine"];
  case "engines":
    return ["name", "typ", "version"];
  case "farms":
    return ["name", "project", "engine", "maxHeapSize"];
  case "servers":
    return ["name", "farm", "host"];
  case "hosts":
    return ["name", "ip", "project", "agentGroup", "platform", "memory", "cores"];
  case "artifacts":
    return ["title", "artifactId", "groupId", "packaging", "latestVersion"];
  case "webapps":
    return ["artifact", "project", "version"];
  case "external-routes":
    return ["path", "target"];
  case "platform-features":
    return ["name", "version", "logo"];
  case "apps":
    return ["name", "title", "group", "artifactId"];
  case "channels":
    return ["app", "base", "channelType", "embedMode"];
  case "app-groups":
    return ["name", "title"];
  case "menus":
    return ["app", "name", "enName", "indexno"];
  case "resources":
    return ["app", "name", "title"];
  case "cdn-components":
    return ["kind", "name", "mountName", "spec"];
  case "micdn-configs":
    return ["project", "config", "components"];
  case "micdn-settings":
    return ["config"];
  default:
    return null;
  }
}

/// 前端 schema 的 alias 与复数是同一套，只有三个带连字符的例外。
private string aliasOf(string path) {
  switch (path) {
  case "platform-features":
    return "platformFeature";
  case "external-routes":
    return "externalRoute";
  case "platform-feature-scripts":
    return "platformFeatureScript";
  case "app-groups":
    return "appGroup";
  case "cdn-components":
    return "cdnComponents";
  case "micdn-configs":
    return "micdnConfig";
  case "micdn-settings":
    return "micdnSettings";
  default:
    return path.endsWith("s") ? path[0 .. $ - 1] : path;
  }
}
