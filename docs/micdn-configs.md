# Micdn 多配置

## 模型

一个 Project 可以有多份 `MicdnConfig`。每份配置是一个部署单元：

```text
MicdnConfig
  hosts:        [10.0.0.31]          # 运行 micdn 的节点局域网 IP
  endpointIds:  [9001, 9002]         # 绑定到本配置的 endpoint
  config:       listen/maven/npm/native/auth/static/www/blob
  components:   组件绑定
```

规则：

- 配置按节点 IP 定义，一个节点只能属于一份配置；
- 一个 endpoint 只能属于一份配置；
- 配置的全部能力暴露到它绑定的所有 endpoint，不存在按 endpoint 或按模块拆分的暴露矩阵；
- `server.xml` 聚合所有配置的节点，每个地址使用对应配置的下载 key；
- 代理按 endpoint 找到所属配置，只挂该配置的 Micdn 路径；
- 机器下载 `GET /api/bashub/micdn/{project}/micdn.xml?host=<ip>` 按 `host` 选配置；
  只有一份配置时直接使用它；多份配置时未带 `host` 就用请求对端地址，没有匹配就返回 404。

## 存储

`bas.cfg_micdn_configs`：

```text
id, project_id, hosts jsonb, endpoint_ids jsonb, config jsonb, components jsonb
```

旧表 `cfg_project_micdn` 在迁移 `20261201-01-micdn-configs.sql` 中转换后删除。迁移规则：

- 每行旧配置生成一条新配置；
- `hosts` 取旧 `config.servers[].host`；
- `endpoint_ids` 取该项目当前全部 `cfg_endpoints.id`；
- `config` 去掉 `servers`，`components` 原样保留。

迁移后如果项目有多个节点，全部节点仍在同一份配置里；需要拆分时在管理台新增配置、
重新分配节点和 endpoint。

## 管理台

`/micdn/projects/:id` 左侧列出配置，右侧编辑选中项：

- 基础：节点 IP（一行一个）、绑定 endpoint、监听地址、仓库鉴权、Blob；
- Static / WWW：组件绑定；
- 预览：该配置的脱敏 `micdn.xml`。

每个配置可单独 Reload；Project 详情页和监控页仍按整个 Project 汇总所有配置的节点。

## 机器下载与 basctl

basctl 的 `micdn:reload` 仍请求原来的 `/api/bashub/micdn/{project}/micdn.xml`，不传
`?host=`。bashub 用请求对端 IP 选择配置，因此：

- 单配置项目：即使 bashub 前面有反向代理，也不需要重打包 basctl；
- 多配置项目：agent 直连 bashub 时按对端 IP 匹配；如果前面有反向代理，对端地址会变成代理地址，
  需要让 basctl 增加 `?host=<本机 IP>`（这需要重新打包 basctl），或让代理保留 TCP 源地址；仅追加 `X-Forwarded-For` 无效。
