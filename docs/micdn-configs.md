# Micdn 多配置

## 模型

一个 Project 有一份项目级 `MicdnSettings`，以及零到多份节点级 `MicdnConfig`（每个配置是一个部署单元）：

```text
MicdnSettings                       # 项目级，所有节点共用
  capabilities: {maven, npm, native} # 仓库能力开关
  devRoot:      https://bas.example.com
  maven:        {remotes: [...]}    # 正式版上游
  npm:          {remotes: [...]}
  auth:         {publishKey, downloadKey, maxSize}
  blob:         {maxSize}
  prune:        {at, npmDevKeep, mavenSnapshotKeep}

MicdnConfig                         # 节点级，按节点 IP 定义
  hosts:        [10.0.0.31]         # 运行 micdn 的节点局域网 IP
  endpointIds:  [9001, 9002]        # 绑定到本配置的 endpoint
  config:       listen
  components:   组件绑定（static/www 绑定即启用）
```

规则：

- 配置按节点 IP 定义，一个节点只能属于一份配置；节点从当前 Project 的主机列表选择；
- 同一份配置内同类挂载名必须唯一：static 挂 `/static/<mountName>/`、www 挂 `/<mountName>/`，
  重名会生成同名 `<bundle>` 或文档路径；static 与 www 各占一片路径空间，可以同名；
- 一个 endpoint 只能属于一份配置；
- 仓库能力（maven/npm/native）与仓库上游、仓库鉴权、Blob 上限、清理都是项目级：
  整个 Project 一起开关，不存在逐节点或逐 endpoint 覆写；
- 节点只决定监听地址与绑定的组件；static/www 由组件绑定决定（有绑定就下发、就暴露路径），
  Blob 是整 Project 共用的存储，Project 有 key 就下发，不按节点开关；
- 下载 key 是项目级的：`server.xml` 只汇集打开了 maven/native 的节点，每个地址用同一个 key；
- 代理按 endpoint 找到所属配置，只挂该配置的 Micdn 路径；
- 机器下载 `GET /api/bashub/micdn/{project}/micdn.xml?host=<ip>` 按 `host` 选配置；
  只有一份配置时直接使用它；多份配置时未带 `host` 就用请求对端地址，没有匹配就返回 404。

## 存储

`bas.cfg_micdn_settings`（一份 Project 一行）：

```text
project_id bigint primary key, config jsonb
```

`bas.cfg_micdn_configs`（节点级）：

```text
id, project_id, hosts jsonb, endpoint_ids jsonb, config jsonb, components jsonb
```

`config` 只有 `listen`。历史迁移：

- `20261201-01-micdn-configs.sql`：旧项目级 `cfg_project_micdn` 拆成多条节点配置
  （`hosts` 取旧 `config.servers[].host`，`endpoint_ids` 取该项目全部 `cfg_endpoints.id`）；
- `20261209-02-micdn-settings.sql`：把仓库能力开关、仓库上游、仓库鉴权、Blob、清理提升到
  `cfg_micdn_settings`（取同一 Project 里 `id` 最小的那份配置的值），节点配置只留 `listen`；
  旧的节点能力开关（static/www/blob）丢弃，改由组件绑定与 Project key 决定。

## 能力

只有仓库通道（maven/npm/native）有开关，都在项目级 `settings.capabilities`，**默认打开**；
static/www/Blob 不设开关，由实际配置决定：

| 能力 | 何时下发/暴露 |
|---|---|
| maven / npm / native | 项目级开关打开时；关闭后整个 Project 都不下发对应 XML 段，endpoint 上不暴露 `/maven`、`/npm`、`/native`，`server.xml` 也不把节点当 maven/native 仓库 |
| static | 该配置绑定了 `static_bundle` 组件时；下发 `<static>` 并暴露 `/static`、`/asset` |
| www | 该配置绑定了 `www_doc` 组件时；下发 `<www>` 并暴露 `/www` 与各文档的挂载路径 |
| blob | Project 有 key 时；下发 `<blob>` 并暴露 `/blob`。Blob 是整 Project 共用的存储，不按节点开关 |

`auth`、`prune` 只服务于已打开的仓库：maven/npm/native 都关闭时不生成 `<auth>`；
maven/npm 都关闭时不生成 `<prune>`。

## 管理台

编辑分成两个独立路由，旧地址 `/micdn/projects/:id` 直接跳到部署页：

- `/micdn/projects/:id/config`「编辑配置」：项目级设置——Maven/NPM/Native 三个能力开关、
  开发版上游根地址（`settings.devRoot`）、仓库上传大小上限、Blob 上传上限、仓库鉴权
  （publish/download key）、Maven/NPM 正式版上游、清理策略；
- `/micdn/projects/:id/deploy`「编辑部署」：配置切换下拉（节点 IP · endpoint，多份配置时点开切换）、
  基础（节点、绑定 endpoint、监听地址）、Static / WWW 组件绑定、脱敏 `micdn.xml` 预览。
  部署页不再有节点能力开关：Static/WWW 绑定组件即生效，Blob 与仓库能力都在项目级设置里。

Maven SNAPSHOT、NPM 开发版、Native 中心上游由项目级根地址加固定后缀 `/maven`、`/npm`、
`/native` 派生，界面不再单独展示。每个配置可单独 Reload；Project 详情页和监控页仍按整个
Project 汇总所有配置的节点。

## 机器下载与 basctl

basctl 的 `micdn:reload` 仍请求原来的 `/api/bashub/micdn/{project}/micdn.xml`，不传
`?host=`。bashub 用请求对端 IP 选择配置，因此：

- 单配置项目：即使 bashub 前面有反向代理，也不需要重打包 basctl；
- 多配置项目：agent 直连 bashub 时按对端 IP 匹配；如果前面有反向代理，对端地址会变成代理地址，
  需要让 basctl 增加 `?host=<本机 IP>`（这需要重新打包 basctl），或让代理保留 TCP 源地址；仅追加 `X-Forwarded-For` 无效。
