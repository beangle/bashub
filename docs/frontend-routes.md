# 前端路由与后端 API 对应表

本文整理 SPA 页面路由、资源列表和后端 API 的对应关系，便于定位页面请求、调整路由或在新增资源时同步修改。

## 基本约定

后端 API 根前缀缺省为 `/api/bashub`，并按能力域分组：

| 能力域 | 前缀 | 负责内容 |
|---|---|---|
| EMS | `/api/bashub/ems` | 应用、应用分组、菜单、channel、菜单关联资源，以及 EMS 运行时配置、会话和菜单 XML |
| 平台配置 | `/api/bashub/config` | Project、构件、群集、主机等平台配置资源，以及配置分发、代理、证书、setline 和主机脚本 |
| Micdn | `/api/bashub/micdn` | Project 的 Micdn 聚合配置、组件目录与 `micdn.xml` |
| 监控 | `/api/bashub/monitor` | 在线节点、立即上报、实例/agent 日志、SSE 跟随、实例启停与 WebSocket 通道 |

| 项目 | 约定 |
|---|---|
| SPA 基址 | `/bashub/`，由 `VITE_APP_BASE` 控制 |
| EMS API | `/api/bashub/ems` |
| 平台配置 API | `/api/bashub/config` |
| 机器配置 API | `/api/bashub/config/{project}` |
| Micdn API | `/api/bashub/micdn` |
| 监控 API | `/api/bashub/monitor` |
| URL 后缀 | `.json` / `.jsonapi` 可省略，路由匹配前会剥离 |
| `{id}` | 数据库主键，用于管理台详情和 JSON:API 资源 |
| `{project}` | 配置的 `qualifiedName`，例如 `orgName.projectName` |
| `{farmIds}` | 逗号分隔的群集 id，用于一次查询多个群集下的服务 |
| `{appId}` / `{appName}` | 前者是 EMS 应用的数据库 id，后者是 EMS 应用名 |

管理台 JSON:API 资源按归属拆分：

| 能力域 | 资源 |
|---|---|
| `/api/bashub/ems` | `apps`、`app-groups`、`channels`、`menus`、`resources` |
| `/api/bashub/config` | `organizations`、`platforms`、`projects`、`proxy-settings`、`engines`、`farms`、`servers`、`hosts`、`artifacts`、`webapps`、`platform-features`、`platform-feature-scripts` |

管理台通用 CRUD 的 API 能力域与主表前缀一致：`bas.ems_*` → `ems`、`bas.cfg_*` → `config`、
`bas.cdn_*` → `micdn` 专用端点。EMS 权限资源名使用不带 `/api/bashub` 根前缀的
`/{能力域}/{资源}`，例如 `/ems/apps`、`/ems/app-groups`、`/config/projects`。
其中 `micdn-configs` 虽是 `cfg_` 表，但不参与通用 CRUD，由 Project 聚合的
`/api/bashub/micdn/projects/{id}` 管理。

所有接口在本文中都写完整路径，不再省略能力域前缀。API 路径必须带能力域；不存在
`/api/bashub/{project}`、`/api/bashub/{resource}` 这类无域兼容入口。

SPA 页面路由使用与后端一致的能力域前缀：`/ems/*`、`/config/*`、`/micdn/*`、`/monitor/*`。
一个页面可以同时调用多个域的接口，但页面入口只注册当前域下的规范路径，不提供旧路径重定向。

## 启动期接口

| API | 用途 |
|---|---|
| `GET /api/bashub/ems/configs.json` | 登录前读取 EMS/CAS 等运行时配置，不校验登录 |
| `GET /api/bashub/ems/sessions` | 获取当前会话用户 |
| `POST /api/bashub/ems/sessions/logout` | 清理本地会话和 cookie，返回 CAS 登出地址 |

## 列表与配置页

下表“资源基路径”是页面通用 CRUD 的 JSON:API 基路径，具体方法见
[通用资源 CRUD](#通用资源-crud)。

| 前端路由 | 页面/资源 | 资源基路径 | 额外接口或说明 |
|---|---|---|---|
| `/home` | 概览，`HomeView` | 无 | 只提供页面导航；启动期使用 `configs` / `sessions` |
| `/config/org-config?tab=projects` | 配置管理，`projects` | `/api/bashub/config/projects` | 名称链接跳到 `/config/projects/{id}` |
| `/config/org-config?tab=organizations` | 机构管理，`organizations` | `/api/bashub/config/organizations` | — |
| `/config/platform-ops?tab=platform-features` | 平台功能，`platform-features` | `/api/bashub/config/platform-features` | 卡片链接跳到 `/config/platform-features/{id}` |
| `/config/platform-ops?tab=platforms` | 平台管理，`platforms` | `/api/bashub/config/platforms` | — |
| `/config/forms/{schema}/{new\|id/edit}` | 通用新建/编辑页，`ResourceFormView` | 按资源 schema 调用对应 API | 替代原资源抽屉表单 |
| 无独立详情路由 | 普通资源详情抽屉，`ResourceDetailPanel` | 按资源 schema 调用详情 API | 从列表数据锚点打开；复杂详情沿用专用路由 |
| `/config/farm-hosts?tab=farms` | 群集管理，`farms` | `/api/bashub/config/farms` | 详情页/编辑页内直接维护服务 |
| `/config/farm-hosts?tab=hosts` | 主机管理，`hosts` | `/api/bashub/config/hosts` | 名称链接跳到 `/config/hosts/{id}` |
| `/config/engines` | 引擎管理，`engines` | `/api/bashub/config/engines` | — |
| `/config/artifacts` | 组件管理，`artifacts` | `/api/bashub/config/artifacts` | 单组件刷新版本：`POST /api/bashub/config/artifacts/update-version`（body `{"ids":[id]}`） |
| `/config/artifacts/:id` | 组件详情，`ArtifactDetailView` | `GET /api/bashub/config/artifacts/{id}`、`GET /api/bashub/config/artifacts/{id}/webapps?include=project` |
| `/config/webapps` | 应用部署，`webapps` | `/api/bashub/config/webapps` | 批量升级：`POST /api/bashub/config/webapps/upgrade` |
| `/ems/app-config?tab=apps` | 应用管理，`apps` | `/api/bashub/ems/apps` | — |
| `/ems/app-config?tab=channels` | 应用端，`channels` | `/api/bashub/ems/channels` | — |
| `/ems/app-config?tab=app-groups` | 应用分组，`app-groups` | `/api/bashub/ems/app-groups` | — |
| `/ems/menu-config?tab=menus` | 菜单管理，`menus` | `/api/bashub/ems/menus` | 导出、导入及支持 `indexno` 重排的新增/修改接口见下文 |
| `/ems/menu-config?tab=resources` | 资源管理，`resources` | `/api/bashub/ems/resources` | 列表 CSV 由前端生成，不调用后端 |

页面保持原有页签组织方式，页签组路由带所属能力域前缀；组内资源仍分别调用自己的
`ems` / `config` API。旧的无域页签组路径和资源独立页面入口都不再注册。
表单和筛选器中的引用下拉会调用对应资源的搜索接口，例如
`GET /api/bashub/config/projects/search?page[size]=300&sort=name`。

## 详情与运维页

| 前端路由 | 页面 | 后端 API |
|---|---|---|
| `/config/projects/:id/external-routes` | 外部路由，`ExternalRoutesView` | 从代理详情进入；`GET/POST/PATCH/DELETE /api/bashub/config/external-routes` |
| `/config/projects/:id` | 配置详情，`ProjectDetailView` | `GET /api/bashub/config/projects/{id}?include=org`<br>`GET /api/bashub/config/farms/search?filter[farm.project.id]={id}&include=engine`<br>`GET /api/bashub/config/hosts/search?filter[host.project.id]={id}`<br>`GET /api/bashub/config/webapps/search?filter[webapp.project.id]={id}&include=artifact`<br>`GET /api/bashub/config/servers/search?filter[server.farm.id]={farmIds}&include=farm,host`<br>`GET /api/bashub/monitor/agents/status`<br>`GET /api/bashub/monitor/agents/{project}/endpoints`<br>`GET /api/bashub/config/projects/{id}/proxy`<br>`GET /api/bashub/config/projects/{id}/proxy-state`<br>`POST /api/bashub/config/projects/{id}/proxy/apply`<br>`POST /api/bashub/micdn/projects/{id}/hosts/{host}/reload`<br>`GET /api/bashub/config/projects/{id}/server`<br>`GET /api/bashub/config/projects/{id}/certificate`<br>`PATCH /api/bashub/config/projects/{id}/certificate`<br>`GET /api/bashub/micdn/projects/{id}` |
| `/micdn/projects/:id/config` | Micdn 项目级设置，`MicdnConfigView` | `GET /api/bashub/micdn/projects/{id}`<br>`PATCH /api/bashub/micdn/projects/{id}/settings` |
| `/micdn/projects/:id/deploy` | Micdn 节点部署，`MicdnDeployView`（旧地址 `/micdn/projects/:id` 跳到这里） | `GET /api/bashub/micdn/projects/{id}`<br>`POST /api/bashub/micdn/projects/{id}/configs`<br>`PATCH /api/bashub/micdn/projects/{id}/configs/{configId}`<br>`DELETE /api/bashub/micdn/projects/{id}/configs/{configId}`<br>`POST /api/bashub/micdn/projects/{id}/configs/{configId}/reload`<br>`GET /api/bashub/micdn/projects/{id}/configs/{configId}/micdn.xml` |
| `/micdn/components` | Micdn 组件目录，`CdnComponentsView` | `GET /api/bashub/micdn/components`<br>`POST /api/bashub/micdn/components`<br>`PATCH /api/bashub/micdn/components/{id}`<br>`DELETE /api/bashub/micdn/components/{id}` |
| `/micdn/components/:id` | 组件详情，`CdnComponentDetailView` | `GET /api/bashub/micdn/components/{id}` |
| `/config/platform-features/:id` | 平台功能详情，`PlatformFeatureDetailView` | `GET /api/bashub/config/platform-features/{id}`、`PATCH /api/bashub/config/platform-features/{id}`<br>`GET /api/bashub/config/platform-features/search`<br>`GET /api/bashub/config/platforms/search`<br>`GET /api/bashub/config/platform-feature-scripts/search?filter[platformFeatureScript.feature.id]={id}`<br>`POST /api/bashub/config/platform-feature-scripts`<br>`PATCH /api/bashub/config/platform-feature-scripts/{id}`、`DELETE /api/bashub/config/platform-feature-scripts/{id}` |
| `/config/hosts/:id` | 主机详情，`HostDetailView` | `GET /api/bashub/config/hosts/{id}?include=project,project.org,platform,features`<br>`POST /api/bashub/config/hosts/{id}/adopt-agent`<br>`GET /api/bashub/config/servers/search?filter[server.host.id]={id}&include=farm`<br>`GET /api/bashub/config/hosts/{id}/webapps?include=artifact`<br>脚本下载：`GET /api/bashub/config/{project}/script/{hostIp}.sh` |
| `/monitor/overview` | 项目总览看板，`ProjectOverviewView` | 汇总所有 Project 的实例、证书与容量风险 |
| `/monitor/agents` | 在线节点，`AgentView` | `GET /api/bashub/monitor/agents/status`（每台 agent 一项，按 project 合并展示）<br>`POST /api/bashub/monitor/agents/{project}/report[?agent=<ip>]`<br>`POST /api/bashub/monitor/agents/{project}/service/{action}[?agent=<ip>]`，`action` 为 `start` / `stop` / `restart`<br>`GET /api/bashub/monitor/agents/{project}/events?instance=&limit=`<br>`GET /api/bashub/monitor/agents/{project}/log?instance=...[&agent=<ip>]`<br>`GET /api/bashub/monitor/agents/{project}/agent-log[?agent=<ip>]`<br>SSE：`GET /api/bashub/monitor/agents/{project}/log/follow?instance=...&tail=...[&agent=<ip>]`<br>`GET /api/bashub/micdn/projects/{id}`<br>`GET /api/bashub/config/endpoints/search?filter[endpoint.project.id]={id}`<br>`POST /api/bashub/micdn/projects/{id}/reload`<br>`POST /api/bashub/config/projects/{id}/proxy/apply` |
| `/monitor/agents/:project/events` | 启停记录（PC），`AgentEventsView` | `GET /api/bashub/monitor/agents/{project}/events?instance=&limit=` |
| `/monitor/agents/:project/history` | 运行历史（整页），`AgentHistoryView` | `GET /api/bashub/monitor/agents/{project}/history?days=180` |

`/config/projects/:id` 只有在存在群集时才请求 `servers/search`；`{farmIds}` 是这些群集 id 的逗号分隔值。
主机详情页的脚本下载使用机器端点，不在 `/config/hosts` 资源下；这里的 `{project}` 是配置的
`qualifiedName`，`{hostIp}` 是该主机的 IP。

### 手机端监控、部署与组件（独立 SPA）

手机端是 `packages/mobile` 里的独立 SPA，与 `packages/web` 平级，部署在 `/m/bashub/`
（`VITE_APP_BASE`）。它有自己的 `index.html`、router、构建产物与部署目录，不挂在 PC 路由下；
PC 路由、PC 页面和 PC 的全局项目选择器保持不变。选定项目后 URL 始终携带 `:project`
（配置的 `qualifiedName`），项目工作区内不再提供全局下拉；顶部项目标题可回到项目列表切换。

| 前端路由（含基址） | 页面 | 后端 API |
|---|---|---|
| `/m/bashub/` | 项目列表（唯一项目切换入口），`MobileProjectsView` | `GET /api/bashub/config/projects/search?include=org`<br>`GET /api/bashub/monitor/agents/summary` |
| `/m/bashub/projects/:project` | 项目概览，`MobileOverviewView` | `GET /api/bashub/monitor/agents/summary`<br>`GET /api/bashub/monitor/agents/status`<br>`GET /api/bashub/monitor/agents/{project}/endpoints`<br>`GET /api/bashub/config/projects/{id}/proxy-state` |
| `/m/bashub/projects/:project/events` | 启停记录：按 Project 或实例列出手工启停事件（时间、操作人/IP、结果），`MobileServerEventsView` | `GET /api/bashub/monitor/agents/{project}/events?instance=&limit=` |
| `/m/bashub/projects/:project/nodes` | 项目节点，`MobileNodesView` | `GET /api/bashub/monitor/agents/status`<br>`POST /api/bashub/monitor/agents/{project}/report[?agent=<ip>]`<br>`GET /api/bashub/monitor/agents/{project}/agent-log[?agent=<ip>]` |
| `/m/bashub/projects/:project/instances/:instance` | 实例详情，`MobileInstanceView` | `GET /api/bashub/monitor/agents/{project}/history?days=30\|180`<br>`GET /api/bashub/monitor/agents/{project}/log?instance=...[&agent=<ip>]`<br>SSE：`GET /api/bashub/monitor/agents/{project}/log/follow?instance=...&tail=...[&agent=<ip>]`<br>`POST /api/bashub/monitor/agents/{project}/service/{action}[?agent=<ip>]`，`action` 为 `start` / `stop` / `restart`<br>`GET /api/bashub/monitor/agents/{project}/events?instance=&limit=` |
| `/m/bashub/deploy` | 部署首页：按项目汇总待升级应用与到期证书，`MobileManageView` | `GET /api/bashub/config/webapps/search?include=artifact`（逐页取全量）<br>`GET /api/bashub/config/endpoints/search`<br>`GET /api/bashub/ems/authorizations?checks=/config/webapps:post` |
| `/m/bashub/deploy/projects/:project` | 项目部署：应用部署列表、新增入口与证书现状，`MobileManageProjectView` | `GET /api/bashub/config/webapps/search?include=artifact`<br>`GET /api/bashub/config/endpoints/search`<br>`GET /api/bashub/ems/authorizations?checks=/config/webapps:post` |
| `/m/bashub/deploy/projects/:project/new` | 新增部署：组件、上下文、代理点、版本与部署目标，`MobileManageAppView`（无 `:app` 时复用为新增） | `GET /api/bashub/config/artifacts/search`（候选限定本项目或通用组件）<br>`GET /api/bashub/config/servers/search?include=farm`<br>`GET /api/bashub/config/artifacts/{id}/versions`<br>`POST /api/bashub/config/webapps`（`artifact` + `project` + `version` + `urls:[]` + `targets`/`endpoints`）<br>`GET /api/bashub/ems/authorizations?checks=/config/webapps:post,/config/webapps:patch` |
| `/m/bashub/deploy/projects/:project/apps/:app` | 应用部署详情/编辑：组件、上下文、代理点、版本与部署目标，`MobileManageAppView` | `GET /api/bashub/config/webapps/search?include=artifact`<br>`GET /api/bashub/config/servers/search?include=farm`（按当前 Project 过滤）<br>`GET /api/bashub/config/artifacts/search`（换组件的候选，逐页取全量后前端搜索）<br>`GET /api/bashub/config/artifacts/{id}/versions`（版本候选，读库缓存；没有缓存时为空列表）<br>`PATCH /api/bashub/config/webapps/{id}`（`attributes.version` + `attributes.contextPath` + `relationships.artifact` + `relationships.targets` + `relationships.endpoints`）<br>`DELETE /api/bashub/config/webapps/{id}`（卸载部署）<br>`GET /api/bashub/ems/authorizations?checks=/config/webapps:patch,/config/webapps:delete` |
| `/m/bashub/components` | 组件列表：顶部分段切换「定制组件 / 通用组件」；定制按项目分组带 Logo，通用平铺，组内按 groupId → artifactId 排序，支持搜索标题 / groupId / artifactId，`MobileComponentListView` | `GET /api/bashub/config/artifacts/search`（逐页取全量后前端搜索） |
| `/m/bashub/components/:artifact` | 组件详情/编辑：定义字段与部署情况，`MobileComponentView` | `GET /api/bashub/config/artifacts/{id}?include=project`<br>`GET /api/bashub/config/artifacts/{id}/webapps?include=project,project.org`（每个 Project 的实际版本与上下文）<br>`PATCH /api/bashub/config/artifacts/{id}`（标题、坐标、打包、平台、版本、上下文、所属项目、开关与描述）<br>`GET /api/bashub/ems/authorizations?checks=/config/artifacts:patch` |
| `/m/bashub/me` | 当前用户、登录/退出，`MobileMeView` | `GET /api/bashub/ems/sessions`<br>`POST /api/bashub/ems/sessions/logout`（由现有 auth 封装） |

`{project}` 是配置的 `qualifiedName`。同一 project 有多台在线节点时，实例日志、agent 日志、立即上报和
启停都必须带 `?agent=<ip>`（`ip` 来自 `/agents/status`）；实例页缺少 agent 且存在多台节点时先让用户
选择，不调用会返回 409 的歧义接口。项目历史按 project 查询，不带 agent，也不新增 token 存储。
监控类写操作权限仍由后端 `/monitor/agents` 私有资源或显式权限串判定。

「部署」只用既有端点，另加一个只读能力查询 `GET /api/bashub/ems/authorizations?checks=resource:action,...`
（一次最多 20 项，返回每项 `allowed`）。它复用路由 guard 的同一份 `authorize`，所以「界面显示可做」
与「后端实际放行」不会分叉；未登记的资源仍是「登录即可」，与 `unknownIsProtected` 一致。部署页据此
隐藏无权动作，不做前端角色推断。手机端不展示 Project key、证书私钥，也不提供 reset-key、
bundle 下载与跨项目批量；部署可在详情页卸载（`DELETE`）。升级、换组件、改上下文/代理点、改版本都只改 `cfg_webapps` 配置并通知在线节点重新拉取，
不触发重启（重启实例后才生效）；改上下文或代理点后还需让代理节点重新应用 bundle（监控页「重载」），也不做部署承诺；
版本是自由文本，不校验仓库里是否存在（与 PC 表单一致）。「组件」页只用 `artifacts` 的既有查询、
`artifacts/{id}/webapps` 与 `PATCH`，不提供新建、删除和版本刷新。

服务器需要把 `/m/bashub/` 指向 `packages/mobile/dist`，并对 `/m/bashub/*` 做 history fallback
到该目录的 `index.html`；`/api` 仍反代到同一个 D 后端，CAS 会话 cookie 同源共用，CAS 的 service
白名单需要包含 `/m/bashub/`；手机端是 PWA，需 HTTPS，`index.html`/`manifest.webmanifest`/`sw.js` 设 `no-cache`。
手机端自动验收只覆盖路由、类型、生产构建与静态布局契约；真实手机上的登录态、触控与横竖屏
体验需要按上表做人工 UAT，自动通过不代表真机已验证。

## 通用资源 CRUD

平台配置资源使用 `config` 域：

| 操作 | 方法与路径 | 说明 |
|---|---|---|
| 列表 | `GET /api/bashub/config/{resource}/search` | 支持 `page[size]`、`sort`、`filter[...]`、`include` |
| 新建 | `POST /api/bashub/config/{resource}` | JSON:API 文档 |
| 详情 | `GET /api/bashub/config/{resource}/{id}` | JSON:API 文档 |
| 修改 | `PATCH /api/bashub/config/{resource}/{id}` | JSON:API 文档 |
| 删除 | `DELETE /api/bashub/config/{resource}/{id}` | 成功返回空 JSON:API 文档 |

EMS 自身资源使用 `ems` 域：

| 操作 | 方法与路径 |
|---|---|
| 列表 | `GET /api/bashub/ems/{resource}/search` |
| 新建 | `POST /api/bashub/ems/{resource}` |
| 详情 | `GET /api/bashub/ems/{resource}/{id}` |
| 修改 | `PATCH /api/bashub/ems/{resource}/{id}` |
| 删除 | `DELETE /api/bashub/ems/{resource}/{id}` |

两个域都只暴露 `hubRegistry()` 中登记且属于该域的资源。Micdn 专用的 `cdn-components`、
`micdn-configs` 不在任何管理台通用 CRUD 中，分别使用 `/api/bashub/micdn/components` 和
`/api/bashub/micdn/projects/{id}`。

菜单新增与修改虽然仍使用 `POST /api/bashub/ems/menus`、`PATCH /api/bashub/ems/menus/{id}`，但由专用处理器
处理 `indexno` 并重排同级节点，不使用通用 CRUD 处理器。

### 专用查询与批量动作

| API | 使用页面 | 说明 |
|---|---|---|
| `POST /api/bashub/config/artifacts/update-version` | `/config/artifacts` | Body 为 `{"ids":[...]}`，从 Maven Central 刷新组件的最新版本；PC 只在组件详情页传单个 id |
| `POST /api/bashub/config/webapps/upgrade` | `/config/webapps` | Body 为 `{"ids":[...]}`，把所选应用版本提升到组件的 `latestVersion` |
| `GET /api/bashub/config/artifacts/{id}/versions` | 手机端 `/m/bashub/deploy/projects/:project/apps/:app` | 返回 `{"latest":"...","versions":[...]}`（`cfg_artifacts.versions` 缓存，周期/手动刷新写入）；缓存为空时为空列表，仍可手输 |
| `GET /api/bashub/config/hosts/{id}/webapps?include=artifact` | `/config/hosts/:id` | 查询部署到该主机上的应用；主机详情同时展示该主机的 setline listen 与 admin 端口 |
| `GET /api/bashub/ems/menus/export?app={appId}` | `/ems/menu-config?tab=menus` | 返回 `{"xml":"..."}` |
| `POST /api/bashub/ems/menus/import` | `/ems/menu-config?tab=menus` | `multipart/form-data`，字段 `app` + `menufile` |

不能把 `POST /api/bashub/{group}/{resource}/{action}` 当作所有资源的通用约定；批量动作是逐项登记的。

## 已有但未接入 SPA 的管理端点

| API | 用途 |
|---|---|
| `POST /api/bashub/config/projects/{id}/reset-key` | 重置配置令牌，返回新 key |
| `GET /api/bashub/config/artifacts/{id}/webapps` | 查询使用某构件的应用部署 |
| `GET /api/bashub/ems/resources/{id}/menus` | 查询引用某资源的菜单 |

## 机器端点

以下接口供 basctl、setline、micdn 等客户端使用，不对应 SPA 页面：

| API | 使用方/用途 |
|---|---|
| `GET /api/bashub/config/{project}/server` | basctl 拉取 `server.xml` |
| `GET /api/bashub/config/{project}/proxy` | 下载 haproxy 代理配置 |
| `GET /api/bashub/config/{project}/certificate` | 下载 HTTPS 公钥证书 |
| `GET /api/bashub/config/{project}/certificate-key` | 下载 HTTPS 私钥 |
| `GET /api/bashub/config/{project}/proxy-bundle` | 下载完整代理配置与证书 bundle |
| `GET /api/bashub/config/{project}/script/{host}` | 下载主机检查脚本 |
| `GET /api/bashub/ems/{project}/menus/{appName}` | 拉取应用的 EMS 菜单与资源 XML |
| `GET /api/bashub/micdn/{project}/micdn.xml[?host=<ip>]` | micdn 节点下载自己的完整配置；按 `?host=` 或对端 IP 匹配配置的 `hosts` |
| `POST /api/bashub/micdn/projects/{id}/hosts/{host}/reload` | 管理台人工触发（Project 详情页 Micdn 卡片逐节点 Reload）：只向该节点下发 `micdn:reload`；`host` 未登记回 404 |
| `POST /api/bashub/micdn/projects/{id}/reload` | 在线节点页使用：按所有配置的 `hosts` 一次 reload 整个 Project |
| `WS /api/bashub/monitor/agents/{project}/channel` | basctl 建立节点通道 |

机器端点的鉴权和配置分发细节见 [`frontend-api.md`](frontend-api.md)。

## 维护来源

| 内容 | 来源 |
|---|---|
| API 能力域与 EMS 资源集合 | `src/bashub/api.d` |
| 前端路由 | `packages/web/src/router/index.ts` |
| 资源路径和表单元数据 | `packages/web/src/resources/index.ts` |
| 前端资源域选择 | `packages/web/src/api/prefix.ts` 的 `resourceApiPath()` |
| 前端 API 封装 | `packages/web/src/api/` |
| 后端路由注册 | `src/bashub/route.d` 的 `buildHubRouter` |
| 鉴权资源名 | `src/bashub/security.d` 的 `resourceNameOf` |
| 机器端点渲染 | `src/bashub/project/` |

新增或调整路由时，至少同步更新能力域定义、路由定义、资源元数据、前端 API 封装和本文表格。
