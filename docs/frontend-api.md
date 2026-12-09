# 后端 API 契约

后端**只提供 API**，页面由独立部署的 SPA 渲染。D 侧路由按能力域分组：

| 用途 | 前缀 | 实现包 | 风格 |
|---|---|---|---|
| EMS | `/api/bashub/ems` | `bashub.route` + `beangle.jsonapi` | 应用/分组/菜单/channel/资源 JSON:API、运行时配置与会话 |
| 平台配置与分发 | `/api/bashub/config` | `bashub.route` + `bashub.project.*` | 平台配置 JSON:API、文本/XML 配置下载 |
| Micdn | `/api/bashub/micdn` | `bashub.project.micdnconfig` | 聚合 JSON 与 XML |
| 监控 | `/api/bashub/monitor` | `bashub.agent.*` | JSON、SSE 与 WebSocket |

URL 契约由 `test/bashub/route_test.d` 覆盖，路由变更以该测试为准。

前端页面路由、列表页资源与这些接口的逐页对应见
[`frontend-routes.md`](frontend-routes.md)。

## 通用约定

- 请求头：`Accept: application/vnd.api+json`（JSON:API 文档），写操作另加 `Content-Type: application/vnd.api+json`。
- URL 后缀（`.json` / `.jsonapi`）在路由前被剥掉，只影响响应格式；两者都可省略。
- JSON/XHR 请求未登录返回 `401`，响应体为
  `{"errors":[{"status":401,"meta":{"redirectUrl":"<CAS 登录地址>"}}]}`；浏览器导航请求直接 302。
- 已登录但无权访问返回 `403`，响应体是标准 JSON:API 错误文档。
- `GET /api/bashub/ems/configs` 不校验登录；其余管理接口默认要求登录。应用文件的
  `<app auth="required">` 是缺省值；只有本机开发才可显式写 `<app auth="none">`，且监听地址必须是
  `localhost` / `127.0.0.1` / `[::1]`，否则 bashub 拒绝启动。
- API 路径必须带能力域；不注册 `/api/bashub/{project}`、`/api/bashub/{resource}` 这类无域别名。
- EMS 权限资源名使用应用内路径 `/{能力域}/{资源}`，不包含可部署变化的 `/api/bashub` 根前缀，
  例如 `/ems/apps`、`/ems/app-groups`、`/ems/menus`、`/config/projects`。
- 分页参数用 `page[number]` / `page[size]`；两者缺失时后端读 cookie `pageSize`，再缺省为 20。
- 排序用 `sort`（`-` 前缀表示倒序）。过滤用 `filter[<属性>]`（如 `filter[project.name]=demo`）；
  多值可用逗号或分号分隔，文本 2–3 个按 `or`，4 个以上及非文本列按 `in`。
- 显式算子写成 `filter[<属性>][<op>]`，支持 `between`、`ge`、`gt`、`le`、`lt`、`in`、`nin`、`eq`、`ne`。
- 列表响应为 JSON:API 文档，分页信息在 `meta.page`：`{number, size, total}`。
- 上传接口是 `multipart/form-data`，**不要设置 `Content-Type`**（boundary 由浏览器生成）。
- 跨域由 `<api cors-origins="...">` 白名单控制（也接受主机名）；同源请求不下发 CORS 头，
  允许来源的预检回 204，不允许的来源回 403。API 响应带 `Cache-Control: no-store`，并统一带
  `X-Content-Type-Options: nosniff`、`Referrer-Policy`；HTTPS 下带 HSTS。

## 前端客户端

SPA 统一使用 `@beangle/ems-app` 的 `EmsJsonApiClient`（`packages/web/src/api/client.ts`），它负责内容协商、
`page[...]`/`filter[...]` 查询串、`URP_SID` 追加与 401/302 跳 CAS。后端接受会话 cookie、
`Authorization: Bearer <CAS session id>` 和 `URP_SID` 查询参数三种登录凭证：

| 方法 | 用途 |
|---|---|
| `get` / `post` / `patch` / `delete` | JSON:API 读写 |
| `upload(path, formData)` | multipart 上传（菜单 XML） |
| `getPlain(path, {query})` | 取非 JSON:API 结构的普通 JSON（如 `{xml}`） |

`packages/web/src/api/resource.ts` 在此基础上提供了通用资源的 `listResource` / `saveResource` /
`removeResource` / `callResourceAction` / `uploadResourceFile`，各页面由 `src/resources/index.ts` 的元数据驱动。
`resourceApiPath()` 按主表前缀选择能力域：`bas.ems_*` 资源（`apps`、`app-groups`、
`channels`、`menus`、`resources`）走 `ems`，`bas.cfg_*` 资源走 `config`。

## `/api/bashub/ems`

### 配置 `configs`

- `GET /api/bashub/ems/configs.json`（**不校验登录**，登录前就要可读，否则前端无从得知 CAS 地址）

按 ems-app 的约定**只下发 `ems_base`**，CAS 地址由前端在该地址后拼 `/cas`：

```json
{
  "ems_base": "https://sas.openurp.net",
  "app_name": "bas-hub",
  "logoUrl": "https://sas.openurp.net/api/platform/config/domains/logo"
}
```

### 会话 `sessions`

- `GET /api/bashub/ems/sessions`：当前登录用户 `{code, name}`
- `POST /api/bashub/ems/sessions/logout`：清理本地会话与 cookie，返回 `{"logoutUrl": "<CAS 登出地址>"}`；
  前端随后跳转 CAS `/logout?service=<当前页面>`，不做后通道单点登出
- 浏览器登录跳转 `{cas}/login?service=<当前页面>`；CAS 回跳带 `ticket` 时，后端用
  `{cas}/serviceValidate` 校验，并把 CAS 的 `authorities` / `permissions` 映射到当前账户。

### 资源（JSON:API）

`ems` 域只暴露 EMS 自身的数据；`configs`、`sessions` 虽不是 CRUD 资源，也作为 EMS 运行时接口保留在这里。

| 操作 | 方法与 URL |
|---|---|
| 查询列表 | `GET /api/bashub/ems/{resource}/search` |
| 新建 | `POST /api/bashub/ems/{resource}` |
| 查看 | `GET /api/bashub/ems/{resource}/{id}` |
| 修改 | `PATCH /api/bashub/ems/{resource}/{id}` |
| 删除 | `DELETE /api/bashub/ems/{resource}/{id}` |

| `{resource}` | 实体 | 说明 |
|---|---|---|
| `apps` | App | EMS 应用登记（`bas.ems_apps`），只登记应用本身（名称/标题/分组/artifactId/依赖项），部署上下文与嵌入方式在 `channels` |
| `app-groups` | AppGroup | EMS 应用分组（`bas.ems_app_groups`） |
| `channels` | Channel | 应用端；`base` 为部署上下文，`channelType` 取 `pc`/`mobile`，`embedMode` 取 `iframe`/`wujie`；同一应用下 `channelType` 唯一 |
| `resources` | Resource | `scope` 为枚举名；新建默认 `Private`/启用；`GET /api/bashub/ems/resources/{id}/menus?include=entry,resources` 返回引用该资源的菜单 |
| `menus` | Menu | 见下方专用端点；下发去掉空参数尾巴的 `entryUrl`；`indexno` 由 `move` 重排 |

写操作请求体：

```json
{ "data": { "type": "channels", "attributes": { "base": "/portal", "channelType": "pc", "embedMode": "iframe" } } }
```

关联用 JSON:API 的 `relationships`（`{data:{type,id}}` 或 `{data:[{type,id}...]}`）；后端按 id 从库中取实体。

### 菜单 XML：`menus`

- `GET /api/bashub/ems/menus/export?app={appId}` → `{ "xml": "<project>...</project>" }`
- `POST /api/bashub/ems/menus/import`（multipart，字段 `app` + `menufile`）→ `{ "success": true }`

## `/api/bashub/config`

### 资源（JSON:API）

平台配置资源都挂在 `config` 域下，并提供统一 CRUD：

| 操作 | 方法与 URL |
|---|---|
| 查询列表 | `GET /api/bashub/config/{resource}/search` |
| 新建 | `POST /api/bashub/config/{resource}` |
| 查看 | `GET /api/bashub/config/{resource}/{id}` |
| 修改 | `PATCH /api/bashub/config/{resource}/{id}` |
| 删除 | `DELETE /api/bashub/config/{resource}/{id}` |

| `{resource}` | 实体 | 说明 |
|---|---|---|
| `organizations` | Organization | 机构 |
| `platforms` | Platform | 操作系统平台 |
| `projects` | Project | 新建时填默认仓库。代理域名在 `endpoints.domain`。证书不放在 project 资源里（避免列表/详情每次携带大字段）：公钥与「私钥是否已设置」走专用端点 `/api/bashub/config/projects/{id}/certificate`。Micdn 配置走专用聚合端点，不再是普通资源 |
| `engines` | Engine | `type` 取 `tomcat-server`/`tomcat`/`undertow`/`jetty`/`any`（与 basctl 的 creator 同名）；`listeners`/`jars` 支持分隔符字符串；`jspSupport` 仅 `tomcat-server` 有效 |
| `farms` | Farm | 群集 |
| `servers` | Server | 群集实例；派生 `qualifiedName`（`群集.服务`）、`hostIp` 与 `displayName`（`群集.服务 (IP)`）；主机只能选当前 Project，代理统一使用 `httpPort`，不再有代理端口 |
| `hosts` | Host | 详细系统版本、CPU 型号和体系结构存在只读 `hardware` JSON；表单只提交名称/IP/Project/组网分组/操作系统/内存/核心数/特性；`POST /api/bashub/config/hosts/{id}/adopt-agent` 从在线 Agent 回填 `hardware`，只回填空的 memory/cores；`GET /api/bashub/config/hosts/{id}/webapps?include=artifact` 返回部署到该主机的应用 |
| `artifacts` | Artifact | 下发计算属性 `gav`；`GET /api/bashub/config/artifacts/{id}/webapps?include=artifact` 返回使用该组件的部署；`versions` 是 Maven metadata 里 `<versions>` 的 jsonb 缓存，由周期刷新与手动刷新写入；`GET /api/bashub/config/artifacts/{id}/versions` 只读该缓存返回 `{latest, versions}`（供手机端编辑应用部署版本时选版本，缓存为空时返回空列表）；`POST /api/bashub/config/artifacts/update-version`（body `{"ids":[..]}`）从 Maven Central 的 `maven-metadata.xml` 刷新 `latestVersion` 与 `versions` |
| `webapps` | Webapp | `enabled=false` 表示临时下线：保留配置和端口，但不生成 server.xml/代理路由、不参与告警和统计；允许 `contextPath` 为空（后台任务），空值不参与代理路由； `contextPath` 是部署上下文；`urls` 是对外 URL 前缀（一行一个，反代/setline 按它转发，留空按 `contextPath`）；`targets` 选择运行 server；新建或更换组件时 `artifact.project` 必须为空或等于 `webapp.project`（历史部署未换组件不受影响）；下发 `gav/artifactName/updatable`。额外 `POST /api/bashub/config/webapps/upgrade`（body `{"ids":[..]}`） |
| `platform-features` | PlatformFeature | 菜单是 `平台与功能` 页签组里的「平台功能」页签 |
| `platform-feature-scripts` | PlatformFeatureScript | 无独立列表页，在平台功能详情页维护；`scripts` 写入时去掉 `\r` |

### 配置凭证 `key`

- 新建配置时 `Project.key` 自动生成（16 字节随机数的十六进制）；**新建之后不随请求改写**，只有显式
  重置才变——重置即吊销，旧 key 的连接下次握手就被拒。
- `POST /api/bashub/config/projects/{id}/reset-key` → `{"id":…,"key":"…"}`（返回新 key，前端直接显示给操作者）。
- key 也随 `GET /api/bashub/config/projects/{id}` 的 `attributes.key` 下发（配置详情页据此展示）。

## `/api/bashub/micdn`

Micdn 资源不挂在通用 CRUD 下，统一在 `/api/bashub/micdn` 暴露。一个 Project 有一份项目级
`settings`（仓库能力开关 maven/npm/native、仓库上游、仓库鉴权、Blob、清理），以及多个节点级
`MicdnConfig`：每份配置按节点 IP 定义，绑定一个或多个 endpoint，把项目级仓库能力与整 Project
共用的 Blob 暴露到这些 endpoint，static/www 则由该配置绑定的组件决定。一个 endpoint 只能属于一份配置；
`config` 只有 `listen`。

| 端点 | 说明 |
|---|---|
| `GET /api/bashub/micdn/projects/{id}` | Project、项目级 `settings`（`capabilities` 为 maven/npm/native；鉴权只回 `publishKeySet`/`downloadKeySet`）、`configs[]`、组件目录；每项含 `hosts`、`endpointIds`、`endpoints[]`、`config`（只有 `listen`）、`bindings` 和脱敏 `xml` |
| `PATCH /api/bashub/micdn/projects/{id}/settings` | 保存项目级设置（`{"config": {...}}`，含 `capabilities` 的 maven/npm/native）；未出现的密钥字段沿用旧值，显式空串表示清空 |
| `POST /api/bashub/micdn/projects/{id}/configs` | 新建一份空配置；编辑页再补齐节点与 endpoint |
| `PATCH /api/bashub/micdn/projects/{id}/configs/{configId}` | 保存节点配置 `hosts`、`endpointIds`、`config`（只有 `listen`）与 `bindings`；节点和 endpoint 不得与其他配置重复 |
| `DELETE /api/bashub/micdn/projects/{id}/configs/{configId}` | 删除配置；endpoint 保留，只是不再暴露 Micdn |
| `POST /api/bashub/micdn/projects/{id}/configs/{configId}/reload` | 只 reload 这份配置的节点 |
| `POST /api/bashub/micdn/projects/{id}/hosts/{host}/reload` | 只 reload 指定节点；`host` 不在该 Project 的任何配置里回 404 |
| `GET /api/bashub/micdn/projects/{id}/configs/{configId}/micdn.xml` | 下载含真实密钥的 XML（`no-store`） |
| `GET/POST /api/bashub/micdn/components` | 组件目录列表/新建 |
| `GET /api/bashub/micdn/components/{id}` | 组件详情、绑定 Project 的部署版本与 context path |
| `PATCH/DELETE /api/bashub/micdn/components/{id}` | 组件修改/删除 |

`hosts` 是运行 micdn 的节点局域网 IP 数组；`endpointIds` 是绑定到这份配置的 endpoint ID 数组。
节点 IP 与 endpoint 都不写入 `micdn.xml`，代理端口统一取该配置的 `config.listen`。

## 机器端点（config / ems / micdn / monitor）

`{project}` 为配置名。`server`、`proxy`、`routes`、`certificate`、`certificate-key` 与
`/api/bashub/micdn/{project}/micdn.xml`、`/api/bashub/monitor/agents/{project}/channel` 使用 Project 令牌鉴权；
推荐发 `Authorization: Bearer <project>:<Project.key>`，
同时校验 URL 中的 Project 与凭证前缀。HTTP 配置下载也接受 Basic（用户名 `<project>`、
口令 `<Project.key>`），便于 `curl -u <project>` 交互输入。凭证形式仍接受只发
`<Project.key>`，但 URL 路径必须使用能力域前缀。
管理台查看最终配置走 `/api/bashub/config/projects/{id}/*`，按登录会话鉴权。其余机器端点按
登录令牌或 Project 令牌鉴权。这些端点由 `bashub.project.*` 直接渲染文本/XML，不依赖
Freemarker 模板运行时，不属于 JSON:API。

| URL | 说明 |
|---|---|
| `GET /api/bashub/config/{project}/server` | 服务器/集群配置；`Authorization: Bearer <project>:<project.key>` 鉴权。`repository` / `snapshot-repo` / `native-repo` 指向该 Project 所有 MicdnConfig 的本地 micdn（每份配置的 `hosts` + `listen` 端口）；没有节点时三个元素都不生成。每个地址的 `token` 取对应配置的 `<auth download-key>`，缺失时生成 `qualifiedName.<随机串>`；多个地址按位置对应各自 token。不再生成 `<host>` 的 setline 端口、`<setline>` 或 `setline-hostname`。不输出通道凭证 |
| `GET /api/bashub/config/{project}/proxy` | 反向代理配置（haproxy）；使用同样的 Project 令牌。输出完整配置：HAProxy 内联 backend 和 `use_backend`，并包含 Micdn 路径。新客户端应优先使用 `proxy-bundle` |
| `GET /api/bashub/config/{project}/certificate` | Project 的 PEM 公钥证书（可含完整证书链）；使用同样的 Project 令牌。未配置时返回空 Body |
| `GET /api/bashub/config/{project}/certificate-key` | Project 的 PEM 私钥；只允许机器令牌下载，`Cache-Control: no-store`。未配置时返回空 Body。管理台永远只返回固定掩码 |

| `GET /api/bashub/ems/{project}/menus/{appName}` | 应用菜单 |
| `GET /api/bashub/micdn/{project}/micdn.xml[?host=<ip>]` | 节点自己的 micdn 配置（maven/npm/native 按项目级 `settings.capabilities` 裁剪；static/www 在该配置绑定了对应组件时下发；Project 有 key 时下发 blob；`auth`/`prune` 只随已打开的仓库下发）；只有一份配置时直接使用它；多份配置时 `host` 匹配各自的 `hosts`，未带时用对端 IP，没有匹配就 404；`<snapshot>`、`<dev>`、`<native>` 上游分别由项目级 `settings.devRoot` 加固定后缀 `/maven`、`/npm`、`/native` 派生，根地址为空时不配置这三个通道；maven/npm/native/www/static 的 base 固定为 `{micdn.home}/maven`、`/npm`、`/native`、`/www`、`/asset`，blob base 固定为 `~/blob`，bucket name 使用 Project qualifiedName；Maven 正式版默认 central + aliyun，NPM 正式版默认 npmmirror + npmjs；`X-Micdn-Token` 或 `Authorization: Bearer <project.key>` 鉴权 |
| `GET /api/bashub/config/{project}/script/{host}` | 主机脚本（按依赖排序） |
| `WS /api/bashub/monitor/agents/{project}/channel` | 节点通道：basctl 主动连上来的 WebSocket（**不是** HTTP 接口，握手用 `Authorization: Bearer <project>:<Project.key>`，兼容只发 key），见下 |
| `GET /api/bashub/config/projects/{id}/server` | 管理台查看最终 server.xml；登录会话鉴权 |
| `GET /api/bashub/config/{project}/proxy-bundle` | `engine=haproxy`；返回 ZIP bundle（manifest、配置、证书、私钥），节点用 Project 凭证鉴权 |
| `GET /api/bashub/config/projects/{id}/proxy-bundle` | 管理台按登录会话下载同一份 ZIP bundle，不需要 Project key |
| `GET /api/bashub/config/projects/{id}/proxy` | 管理台查看 haproxy 的最终代理配置；登录会话鉴权 |
| `POST /api/bashub/config/projects/{id}/proxy/apply` | 管理台触发代理应用：body `{engine, endpoint}`；按 endpoint 的 `ips` 向在线 agent 下发 `proxy:apply`，返回逐节点 `{host, ok, error?, data?}`；登录会话鉴权 |
| `GET /api/bashub/config/projects/{id}/proxy-state` | 按 endpoint/IP 返回当前 bundle hash 与最近一次成功应用的记录对比：`{name, engine, hash, nodes:[{ip, state, appliedHash?, appliedAt?}]}`，`state` 为 `applied` / `pending` / `unknown` / `error`；登录会话鉴权 |
| `GET /api/bashub/config/projects/{id}/certificate` | 管理台读取 PEM 公钥证书与 `keySet`（私钥原文永不回显）；登录会话鉴权 |
| `GET/PATCH /api/bashub/config/projects/{id}/endpoints/{name}/certificate` | 读取/保存 endpoint 证书；返回 `certificateNotAfter`，自动解析失败时可用请求字段手工填写；私钥不回显 |

节点代理配置由 bashub 生成完整 bundle，`basctl proxy apply` 负责校验和应用；机器侧不再需要常驻 agent 或 peers 汇聚。

## `/api/bashub/monitor`（节点与监控）

### `/api/bashub/monitor/agents/{project}/channel`

生产机上的 basctl 主动拨一条出站 WebSocket 到这里，报主机与实例的**现状**，并接收固定原语
（立即上报 / 取日志 / 启停实例）。这条通道与「浏览器连服务端」的那条**不是一回事**：

- 谁连谁：**basctl 出站**（生产机多在 NAT 后面），不是浏览器连进来。
- 鉴权：**握手时就认**——推荐 `Authorization: Bearer <project>:<Project.key>`，URL 里的
  `{project}` 同时参与校验；仍兼容只发 `<Project.key>` 的旧客户端。
  未通过的连接在握手阶段被关掉，拿不到一个字节的协议。因此这一段路径**必须放行**（不能挂 CAS
  拦截器，升级请求不能被 302）。
- 端点：`ws(s)://<host>/api/bashub/monitor/agents/{project}/channel`；**一个 project 可以有多条连接**
  （多台机器共用一个 project），按握手头 `ip: <addr>[,<addr>…]` 区分：hub 过滤掉非法地址，只保留与
  hosts 配置命中的那个作为 `project@ip` 身份。不同 IP 的连接并存，只有同一 IP 重新登录才顶替
  旧连接（1008 `superseded`）。头里没有合法 IP 返回 400，合法但不在该 project 的 `hosts.ip`
  里返回 403（不做“没配置就放行”的兜底）——不把多台机器折叠成一条连接。同一 `project@ip` 60 秒内
  反复被顶掉时记一条 WARN（`agent reconnected again …`），每分钟最多一条。
- 消息协议、原语表、节拍：**唯一权威在 basctl 仓库**
  （[docs/channel-protocol.md](https://github.com/beangle/basctl/blob/main/docs/channel-protocol.md)），
  本仓库 D 侧的 `bashub.agent.*` 是服务端实现（信封编解码 + 现状快照 + 内存登记册 + 握手鉴权），
  行为以同一份协议文档为准。
- 读完整现状：`GET /api/bashub/monitor/agents/status` → `{"agents":[…]}`，**每台机器一项**（同一 project
  可能有多项，按 `ip` 区分）：project / projectId / projectTitle / ip / host / org / basctl / bas / basHome /
  supports / connectedAt / lastSeenAt / os / basReport / health。`projectId` 供前端跳到配置详情；
  `projectTitle` 是 project 的说明，SPA 用它当卡片大标题（`org` 只用于 Logo 与兜底）。
  只在线的、只留最近一次；断连即摘除。`?project=<qualifiedName>` 只返回该项目的在线节点；
  项目监控页必须带这个参数，不能拉全部项目再在前端过滤。`basReport.instances` 只含运行中实例；
  `basReport.declared` 是本机 `server.xml` 声明的实例，控制台按 `id` 合并两者，停止后仍保留实例行并
  提供启动入口。`basReport.instances[].webapps[].title` 与 `basReport.declared[].webapps[].title`
  都由 hub 读 project 的 webapp 配置反查 artifact.title 后补上（先按 gav，再按 context）：agent 只上报 gav/context，不扩协议，
  也不要求 SPA 有配置读取权限。运行实例还带 `deployment`：`state` 为 `ok` / `undelivered` / `restart` / `unknown`，
  `items` 列出差异项（`action` 为 `load` / `remove` / `restart`，带 `uri`/`context`，端口差异带 `reason:"port"` 与
  `configured`/`running`）。判定按 server（`farm.name`）对比 hub 配置、agent 的 `declared`（本机 server.xml）与
  `instances`（运行态）：新增/移入目标 → 待加载，删除/移出目标 → 待删除，版本/组件/上下文/urls/端口变化 → 待重启，
  hub 配置与 `declared` 不一致 → 未下发。只看在线节点；`libs`/`unpack` 等 agent 未上报的字段看不出来。`org` 是 project 所属机构的展示信息 `{name,title,shortTitle,logoUrl}`（按 project
  名的 `org.` 前缀从 `organizations` 查得），SPA 只用它的 Logo 与兜底标题；查不到就省略该字段。
- 读轻量摘要：`GET /api/bashub/monitor/agents/summary` → `{"agents":[…]}`，可用
  `?project=<qualifiedName>` 只取一个项目；每台机器一项，只含
  project / projectId / projectTitle / ip / host / org / basctl / bas / supports / connectedAt / lastSeenAt / healthAt / health
  以及 `running` / `stopped` 计数、`memoryPercent` / `diskPercent` 水位和 `cpu` 摘要，不携带完整 OS
  与 webapps，供项目列表做轻量告警。SPA 的实例表
  要显示 pid / 端口 / webapps，因此每 30 秒轮询的是当前项目的完整 `/agents/status?project=...`；
  点节点的“刷新”会先让 agent 重报再取一次。
- 读端点健康：`GET /api/bashub/monitor/agents/{project}/endpoints` →
  `{"nodes":[{ip, online, sampledAt, ageSeconds, stale, available,
  endpoints:[{name,domain}], servers:[{backend,name,addr,status,checkStatus,lastChangeSeconds}]}]}`。
  同一 IP 上的多个端点合并为一个 node：`endpoints` 列出全部端点；stats socket 只有一份，
  后端状态按节点而不是按域名区分。在线节点的
  `report:health.proxy` 优先；节点离线时用 `bas.mon_endpoint_health` 的最后一份，并以 `stale` 标记；
  在线但没报 `proxy` 的节点按「统计不可用」处理，不回退旧快照。
- 手工启停记录：`GET /api/bashub/monitor/agents/{project}/events?instance=&limit=` 返回 `{data:[{id,instance,action,operator,operatorName,operatorIp,agentIp,ok,detail,at}]}`，最新在前；`limit` 1–500，缺省 100。记录由 `POST .../service/{action}` 写入 `bas.mon_server_events`（含操作人、操作人 IP、执行节点与结果），节点离线/超时/失败也记一条。
- 读运行历史：`GET /api/bashub/monitor/agents/{project}/history?days=180`。`days` 取 1–180，
  缺省调用方传 180。返回 `{project, projectId, from, to, days, samples:[{at, servers:{id:state}}]}`，
  `samples` 按时间升序；页面一次取回整个 project 的所有 server 状态，再在 SPA 本地计算
  每个 server 的每日运行/停止/异常计数、可用率、最近状态和状态变化。单 server 视图直接复用
  这份数据，不再按 `instance` 单独请求。
  历史来自 `bas.mon_server_samples`，每个 project/采样点一行（`project_id + sampled_at + servers JSONB`），
  只在 hub 的 `<agent health-interval>` 采样窗口内由 `report:health` 触发写入：同一 project 下所有 agent 的
  health 先合并成一份（按 server id 取并集），同一分钟重复触发用最新合并结果覆盖，保留 180 天；
  历史存储未启用时返回 503，project 不存在返回 404，表未迁移或其他数据库查询失败返回 500。
- 授权：`/api/bashub/monitor/agents/*` 的 GET（在线状态、历史、日志）允许已登录用户查看；
  立即上报、启停实例等写操作要求 EMS 中 `bas-hub` 的 `/monitor/agents` 资源为 **Private**
  且已授权当前用户的角色。EMS 会话的 `authorities` 是角色 ID（如 `"42"`），JSON 会话也没有
  `isRoot`，因此不能按 `ROLE_ADMIN` 或 root 配置。资源未登记、资源不是 Private 或角色不命中时，
  写操作一律 403；资源授权缓存最长 300 秒刷新。其它 CAS 来源若在 `permissions` 中提供
  `/monitor/agents:*`，也可作为显式授权。
- 选 agent：同一 project 有多台在线 agent 时，写操作和日志类接口用 `?agent=<ip>` 指定目标
  （`ip` 取自 `/agents/status`）；只有一台时可以省略；多台且省略返回 409，附带可选地址列表。
- 立即刷新：`POST /api/bashub/monitor/agents/{project}/report[?agent=<ip>]` → 202 表示 `report:now`
  已入队；节点离线 404，agent 未申报该能力 409。随后到达的 `report:os` / `report:bas` 会覆盖现状。
- 立即采样：`POST /api/bashub/monitor/agents/{project}/health` → 202 `{requested:n}`，hub 向该 project
  的在线节点下发 `report:health`；没有可采样节点时 404。`POST /api/bashub/monitor/agents/health` 对
  所有在线 project 各采样一次。服务端按 project 限流 10 秒，避免页面轮询打爆节点；快照随后才到达。
- 读日志：`GET /api/bashub/monitor/agents/{project}/log?instance={farm.server}&from={from}&to={to}&tail={n}[&agent=<ip>]`。
  `instance` 必填且只能是一层普通目录名；`from` / `to` 可省略，省略时交给 agent 取默认窗口；
  `tail` 只在 `from` / `to` 都省略时生效，取最后 N 行。
  成功返回 `{total, from, to, lines:[…]}`；节点离线 404、5 秒无应答 504、agent 返回失败 502。
- 读 agent 日志：`GET /api/bashub/monitor/agents/{project}/agent-log?from={from}&to={to}&tail={n}[&agent=<ip>]`。
  窗口参数与实例日志相同，但没有 `instance`；返回同样的 `{total, from, to, lines:[…]}`。
- 启停实例：`POST /api/bashub/monitor/agents/{project}/service/{action}[?agent=<ip>]`，`action` 取 `start` / `stop` /
  `restart`，body 为 `{"instance":"{farm.server}"}`。接口等到 agent 执行完才返回，成功为
  `{"data":{"state":"running"|"stopped","pid":123}}`；节点离线 404、未申报能力 409、
  2 分钟无应答 504、agent 执行失败 502。`stop` / `restart` 是破坏性动作，前端二次确认。
- 启停失败详情：502 错误文档的 `errors[0].meta` 可带 `{detail?, logTail?, truncated?}`。`detail`
  最多 8 KiB，`logTail` 最多 100 行；完整内容继续通过实例日志接口读取。
- 跟随日志：`GET /api/bashub/monitor/agents/{project}/log/follow?instance={farm.server}&tail={n}[&agent=<ip>]`，
  响应 `text/event-stream`。首次取最后 `tail` 行（缺省 200、上限 2000），之后 hub 每 3 秒向 agent
  发一次 `log:read`，增量用 `from=上次 to + 1`；浏览器侧只维持一条 SSE 连接。
  - `event: lines`，`data` 为 `{total, from, to, lines, reset}`。`reset=true` 表示首次尾部或
    日志轮转，客户端应替换现有窗口；`false` 表示追加。
  - 事件 `id` 是该窗口的 `to`。浏览器断线重连会自动带 `Last-Event-ID`，服务端从
    `Last-Event-ID + 1` 继续，避免重复推送。
  - 空闲时发送 `: keepalive` 注释；流内错误用 `event: failure`，不会与 EventSource 自己的
    连接错误事件同名。节点离线 404、agent 未申报 `log:read` 409。
  - agent 侧协议不变：仍是普通区间 `log:read`，SSE 只存在于 hub ↔ 浏览器之间。
- SPA 页面：`/monitor/agents` 展示在线节点、实例状态、运行历史与 `hello.supports`；操作系统指标与
  webapps 明细按需加载。支持刷新节点快照（先下发 `report:now`，再读 `/agents/status`）、按区间读实例
  或 agent 日志、SSE 跟随与实例重启 / 停止。跟随断线由 `EventSource` 自动重连；节点快照每 30 秒自动刷新一次。
  多个 project 同时在线时**一次只展示一个**：右上角下拉切换，选择记在浏览器 localStorage，当前 project
  离线后自动退回列表里的第一个。运行历史是独立页面 `/monitor/agents/:project/history`；卡片头部的
  “配置”按 `projectId` 跳到该 project 的配置详情。

## native engine

见 [native-engine.md](native-engine.md)。
