# Changelog

## v0.0.9 (unreleased)

- **Micdn 编辑拆成配置与部署**：Micdn 编辑分成两个独立路由，旧地址 `/micdn/projects/:id` 跳到部署页。`/micdn/projects/:id/config`「编辑配置」放项目级设置：Maven/NPM/Native 能力开关、开发版上游根地址、仓库上传大小上限、Blob 上传上限、仓库鉴权、Maven/NPM 正式版上游、清理策略；`/micdn/projects/:id/deploy`「编辑部署」放配置切换、节点与 endpoint、监听地址、Static/WWW 组件绑定与脱敏 `micdn.xml` 预览（不再有节点能力开关）。Project 详情页的 Micdn 卡片同时给出「项目设置」与「编辑部署」入口。
- **Micdn 项目级设置**：仓库能力开关（maven/npm/native）、仓库上游（开发版根地址 + Maven/NPM 正式版上游）、仓库鉴权、Blob 上传上限与清理策略从每份节点配置提升为项目级一份 `MicdnSettings`——一份 Project 的所有 Micdn 节点共用同一套仓库能力、同一套上游、同一个下载 key、同一个 blob 上限与清理时间。节点配置只留 `listen`。存储表 `bas.cfg_micdn_settings`（`project_id` 主键 + `config`），迁移 `20261209-02-micdn-settings.sql` 取同一 Project 里 `id` 最小的那份配置的值，其余配置的这些字段丢弃。`server.xml` 的下载 key 随之变成项目级。
- **Micdn 能力**：只有仓库通道有开关——项目级 `settings.capabilities` 管 `maven`/`npm`/`native`，默认打开，关闭后不下发对应 `micdn.xml` 段、不在 endpoint 上暴露对应路径，`server.xml` 也只汇集打开了 maven/native 的节点。static/www/Blob 没有开关：绑定 `static_bundle`/`www_doc` 组件就下发并暴露对应路径，Project 有 key 就下发 Blob（整 Project 共用的存储）；旧节点配置里的 `capabilities.static/www/blob` 在迁移时丢弃。
- **Micdn 开发版上游根地址**：不再分别配置 Maven SNAPSHOT、NPM 开发版、Native 中心上游，也不再按浏览器 origin 或请求 origin 现算；改成一个项目级的「开发版上游根地址」（`settings.devRoot`），三个上游分别是它加固定后缀 `/maven`、`/npm`、`/native`，后缀固定、界面不再单独展示。迁移 `20261209-01-micdn-dev-root.sql` 从旧 `maven.snapshotRemote` 反推根地址并删除 `maven.snapshotRemote`、`npm.devRemote`；正式版上游（central+aliyun / npmmirror+npmjs）仍是可编辑的列表。
- **Micdn 节点从主机选择**：Micdn 配置的「节点 IP」由逐行手输改为在当前节点上点开下拉，从当前 Project 的 `hosts` 选择（沿用监控页项目标题处切换项目的下拉形态，可多选；候选显示主机名 · IP，已被其他配置占用的 IP 置灰）；仍按 IP 存入 `hosts`，下载与匹配逻辑不变。已保存但后来从主机列表移除的 IP 以「不在主机列表」保留，可移除不会静默丢失。
- **Micdn 逐节点 reload**：Project 详情页 Micdn 卡片把节点列成表格（节点 IP、监听、endpoint、运行状态：运行中/已停止/Agent 离线），每行单独 reload，只对该节点下发 `micdn:reload`（新端点 `POST /api/bashub/micdn/projects/{id}/hosts/{host}/reload`，节点未登记回 404）；原来一次 reload 整个 Project 的按钮移除，单份配置的 reload 仍在编辑部署页。
- **Micdn 配置切换**：`/micdn/projects/:id` 不再用左侧列表，改在编辑区顶部把当前配置（节点 IP · endpoint）做成下拉，有多个配置时点开切换；右侧仍保留 Reload 与删除配置。
- **Micdn 多配置**：一个 Project 可有多份 MicdnConfig，每份按节点 IP（`hosts`）定义并绑定一个或多个 endpoint；配置的能力暴露到全部绑定 endpoint，一个 endpoint 只能属于一份配置。`cfg_project_micdn` 迁移为 `cfg_micdn_configs`，原配置自动转为一条记录（hosts 取原 `servers`，endpoint 取项目当前全部代理点），迁移 `20261201-01-micdn-configs.sql`。机器下载按节点 IP 选择配置；管理台改为配置列表、逐份编辑与 reload。
- **手机端「部署」标签**：手机端底部由「监控 / 我的」扩为「监控 / 部署 / 我的」（标签图标用火箭）；`/m/bashub/deploy` 按项目汇总待升级应用与 30 天内到期证书，`/m/bashub/deploy/projects/:project` 列出项目的应用部署与证书；点单条应用进 `/deploy/projects/:project/apps/:app` 详情页，可改组件、上下文、代理点、版本（从组件已发布版本选或手输）与部署目标。已停用的部署不在手机端列出。可升级判定沿用后端 `updatable`（列表行显示「当前 → 目标」）；在详情页改版本只改配置并通知在线节点重新拉取，不会重启实例（重启实例后才生效）；不展示 Project key 与证书私钥，不提供 reset-key、bundle 下载与跨项目批量；部署可在详情页卸载。原 `/manage` 路由随标签一并改为 `/deploy`，旧链接不再可用。
- **证书过期时间**：解析只在保存时做（从公钥取 notAfter 落库，解析失败才用人工填的值）；列表与证书详情只回 `certificate_not_after` 原列，前端不再动态解析。PC 的证书编辑弹窗以前没预填该字段、保存会把它当空串提交，现在按当前值预填，手工填过的日期不会再丢。
- **部署首页项目卡片**：项目列表与监控页同一套身份块——机构 Logo（缺省用首字）、名称与 qualifiedName 同行、下方机构名；右侧仍是待升级与证书到期角标。
- **部署项目页组件行**：每个组件的行改为「标题 + 当前版本」一行（可升级时显示「当前 → 目标版本」，目标版本用预警色），第二行显示部署上下文；去掉原来单独的向上箭头，版本号靠右对齐成一列，方便竖着比较。
- **部署详情页可改组件与上下文**：详情页由「只读事实 + 版本 + 部署目标」改为「组件与访问（组件 / 上下文 / 代理点）+ 版本 + 部署目标」三卡；组件通过可搜索的底部弹层更换（列标题、artifactId、默认上下文与最新版本），换组件时按 PC 的 `refDefaults` 带出新组件的最新版本与默认上下文（组件没有默认上下文时保留当前上下文）；上下文与代理点绑定，填了上下文必须选至少一个代理点、清空上下文会一并清空代理点；换组件/改上下文/动代理点保存前弹确认列出差异，只改版本或目标仍直接保存。保存提交 `artifact`、`contextPath`、`version`、`targets`、`endpoints`，`urls`/`libs`/`enabled` 仍只在 PC 改。
- **手机端去掉「全部升级」**：项目部署页不再提供批量升级，可升级仍在行上标出「当前 → 目标版本」，需要升级时进部署详情逐个调整版本。
- **手工启停记录**：PC/手机触发的实例 start/stop/restart 写入 `bas.mon_server_events`（实例、动作、操作人、操作人 IP、执行节点、结果与原因）；新增 `GET /monitor/agents/{project}/events` 查询，PC 在线节点页每个 Project 加「启停记录」、实例详情显示最近 20 条；手机项目概览加「启停记录」入口、实例页显示该实例最近记录。节点离线/超时/失败也记录。
- **代理配置应用状态**：`cfg_endpoints.proxy_applied` 按 IP 记录最近一次成功应用的 bundle hash + 时间（`proxy/apply` 成功时写入）；`GET /config/projects/{id}/proxy-state` 对比当前 manifest hash，PC 代理页和手机项目概览显示「代理待应用」。不改 agent、不轮询；首次升级后未知，应用一次后才有基准。
- **部署配置对账**：`GET /monitor/agents/status` 的每个运行实例新增 `deployment`（`ok` / `undelivered` / `restart` / `unknown` + `items`）；按 server 对比 hub 配置、agent `declared` 与运行 `instances`，新增/移入 → 待加载，删除/移出 → 待删除，版本/组件/上下文/urls/端口变化 → 待重启，配置未到节点 → 未下发；实例页显示明细，停止的实例配置一致时不额外提示，只有未下发才标记「配置未下发」；节点/项目概览汇总待生效数量，只提示不自动重启。`libs`/`unpack` 等 agent 未上报字段为盲区。
- **手机端卸载部署**：部署详情页加「卸载部署」（`DELETE /config/webapps/{id}`，需 `/config/webapps:delete`），确认后删除配置并解除目标/代理点关联，回到项目部署页；已运行实例不会自动停止，重启后不再加载。
- **手机端新增部署**：部署项目页的「应用部署」卡片加「新增」，复用部署详情表单（组件、上下文、代理点、版本、部署目标），组件候选限定当前项目或通用组件；新增成功跳到该部署详情。
- **部署组件限定**：新建部署或更换组件时只能选当前项目自己的组件或通用组件（`artifact.project` 为空），PC 表单与手机端换组件候选都按此过滤，后端在写入时校验并对跨项目引用返回 400；已部署且本次没换组件的历史数据不受影响，仍可改版本/上下文/目标。
- **组件版本候选缓存**：`bas.cfg_artifacts` 新增 `versions`(jsonb) 保存 Maven metadata 的版本列表，周期刷新与手动 `update-version` 一并写入；`GET /config/artifacts/{id}/versions` 改为只读库，手机打开部署详情、切换组件不再实时访问 Maven Central。迁移 `20261127-02-artifact-versions-cache.sql`。
- **组件版本刷新不再阻塞事件循环**：周期刷新改为独立 `curl` 子进程（一次一个、每个 connect 5s / 总 30s）+ 定时轮询回收结果，事件循环只做写库；新增配置 `artifact-refresh-minutes`（0 关闭，缺省 360，上限 7 天），手动 `update-version` 仍是同步请求。
- **组件编辑按打包类型收窄**：jar/war 不再显示面向平台、分类器与可执行文件（保存时面向平台固定 Noarch、可执行文件置空），tar.gz 不再显示需要解析/JSP/WebSocket（保存为 false），改为显示面向平台、分类器与可执行文件；打包类型去掉 `bin`（PC 与手机端都不再提供），迁移 `20261127-01-artifact-packaging-drop-bin.sql` 把历史 `bin` 归并为 `tar.gz`。
- **手机端「组件」标签**：底部由「监控 / 部署 / 我的」扩为「监控 / 部署 / 组件 / 我的」；`/m/bashub/components` 顶部分段切换「定制组件 / 通用组件」：定制按项目分组、带项目 Logo，通用平铺，组内按 groupId → artifactId 排序，并支持按标题 / groupId / artifactId 搜索；`/m/bashub/components/:artifact` 展示组件定义与各 Project 的部署情况（点一条跳对应部署详情），并可用 `PATCH /config/artifacts/{id}` 编辑标题、坐标、打包类型、面向平台、最新版本、部署上下文、所属项目、可执行文件、解析/JSP/WebSocket 开关与描述。不新建、不删除、不刷新最新版本；编辑需 `/config/artifacts:patch`，无权限时只读。
- **组件项目归属文案**：「默认项目」改称「所属项目」（PC 表单与详情、手机端一致，表示该组件只属于所选项目）；项目下拉统一 `qualifiedName`（英文）在前、中文标题在后，并按英文名排序。
- **组件刷新入口收敛**：组件列表页的批量「刷新最新版本」移除，只在组件详情页提供单组件刷新；批量刷新只由后台周期任务执行，且一次只跑一个。手机端部署页的「刷新最新版本」入口此前已去掉。
- **能力查询端点**：新增 `GET /api/bashub/ems/authorizations?checks=resource:action,...`（一次最多 20 项），用与路由 guard 相同的 `authorize` 回答当前会话能否执行；手机端据此隐藏无权写操作，不做前端角色推断。未登记资源仍按 `unknownIsProtected`「登录即可」，与后端实际放行一致。
- **项目上下文移到抽屉标题**：主机、群集和应用部署的编辑/新建抽屉不再显示不可修改的「配置」下拉，当前 Project 直接显示在抽屉标题旁，表单栅格可用空间更大。
- **上下文与代理点绑定**：填写上下文后必须选择代理点，选择代理点后必须填写上下文；应用部署列表不再显示代理点、解压执行两列。
- **无上下文的后台任务**：`cfg_webapps.context_path` 改为可空；没有上下文的部署不参与 HAProxy/Nginx 路由生成。新增迁移 `20261124-01-webapp-context-nullable.sql`。
- **引擎不再绑定配置**：引擎管理的「配置」列和表单项删除，`cfg_engines.project_id` 一并删除（迁移 `20261128-03-engine-drop-project.sql`）；引擎由群集通过 `engine_id` 引用，不再归属于某个 Project。
- **列表排序**：应用部署「名称」等关系列补 `sortKey` 恢复排序；资源页签切换不再沿用上一张表的 `sort`，URL 中不属于当前资源的排序字段会被忽略；数据库直接列默认可排序，组合/计算列才显式关闭。
- **JSON 多行字段提交修复**：引擎的监听器/依赖 Jar、应用部署的对外路径按 JSON 数组提交，避免后端 JSON 列校验失败。
- **项目总览排序**：按组织名称分组，同组织内按 `qualifiedName` 排序。
- **磁盘监控显示调整**：磁盘行按挂载路径显示总容量/可用容量，不再显示挂载点数量；`/boot` 不计入监控。
- **全局 Project 上下文**：顶部栏增加 Project 选择器，所有以 Project 为工作域的页面共用同一个当前 Project；切换功能后仍保持同一选择。
- **外部路由**：新增 `/config/projects/{id}/external-routes`（不占菜单，从代理详情进入），按 `path -> host:port` 把外部系统接入 HAProxy map / Nginx location；支持启用/停用。
- **HAProxy 路由 map 预览**：Project 详情的代理页在 HAProxy 类型下增加 `bas-routes.map` 只读预览和复制，内容与代理 bundle 一致。
- **应用部署临时下线**：新增 `cfg_webapps.enabled`（默认 true，界面名「启用」）；关闭后保留配置和端口，但不再生成 server.xml/代理路由，也不参与告警和统计。新增迁移 `20261124-02-webapp-enabled.sql`。
- **应用部署自动带入代理点**：选择组件并自动填入上下文后，如果当前 Project 只有一个代理点则自动选中；有多个代理点时留空，要求用户明确选择。
- **项目总览看板**：新增 `/monitor/overview`，按 Project 汇总在线节点、实例运行、证书到期、磁盘/内存风险，并提供正常/警告/严重汇总；每 30 秒自动刷新并显示倒计时。
- **左侧菜单重排**：按「配置与监控 / 配置管理 / 应用管理」三组组织，菜单项固定登记项目配置、主机配置、部署维护、在线监控、操作系统、引擎管理、组件维护、静态资源、应用维护、菜单管理。
- **编辑页表单布局**：全页表单居中为 1040px 工作区；默认使用三列栅格，短字段较多的代理点、主机、引擎、应用、应用端、组件均按三列布局，多行字段占整行，并按业务分组，减少超长输入框和大面积空白。
- **资源新建/修改改为独立页面**：资源列表的「新建」「编辑」不再打开抽屉，统一进入 `/config/forms/{schema}/{new|id/edit}` 全页表单；普通配置资源的详情从列表数据锚点直接打开抽屉；跨实体、长关系的复杂详情仍使用独立详情页。
- **列表状态保持**：分页、排序、筛选写入 URL，进入表单带 `returnTo`；保存、取消和浏览器后退回到原页。
- **抽屉保留范围**：抽屉只用于只读详情/简易查看，复杂编辑不再使用。
- **应用部署表单**：新建/修改时「运行在」必填；「代理点」和上下文路径可选（后台任务可以没有上下文）；对外路径可留空（按上下文回退）。字段布局调整为「运行在 + 解压执行」「上下文 + 代理点」「对外路径」「扩展库」；对外路径减少行数。
- **群集内嵌服务管理**：群集编辑页直接展示该群集的服务表，可新增/编辑/删除；不再提供独立服务页。
- **平台功能删除**：平台功能详情页增加删除入口，删除前先清理该功能的平台脚本，避免外键冲突。
- **服务表单收紧**：主机下拉限制为当前 Project；移除服务「代理端口」，代理统一使用服务 HTTP 端口；堆上限默认 0 且可留空。
- **代理点证书编辑入口**：代理点表单移除只能填公钥的 `certificate` 字段，统一到 Project 详情「证书」页的公钥/私钥编辑器维护。
- **逐节点操作错误**：代理应用和 Micdn reload 失败时不再只显示节点 IP，而是弹出每台节点的 `error` 与 Agent/helper 返回的 `detail`，可直接看到缺少 haproxy、helper 失败等具体原因。
- **主机硬件现状**：Host 的详细系统版本、CPU 型号和体系结构折叠到只读 `hardware` JSON；
  表单只保留名称、IP、Project、组网分组、操作系统、内存、CPU 核心数和系统特性。新增
  `POST /api/bashub/config/hosts/{id}/adopt-agent`，从在线 Agent 回填 hardware，且只回填空的
  memory/cores，不覆盖人工配置。
- **Micdn 清理策略**：生成 `<prune at="03:30" npm-dev-keep="1" maven-snapshot-keep="1"/>`，
  由各 micdn 按本地时区执行；不再由 bashub 起定时器。
- **共享上游令牌**：`<snapshot download-token>` 同时下发为客户 micdn 的 `<snapshot token>` 和
  `<dev token>`，用于代理中心 micdn 的 SNAPSHOT/dev 下载；不落库、界面不展示。
- **人工 reload**：新增 `micdn:reload` 原语、`POST /api/bashub/micdn/projects/{id}/reload`
  和 Project 详情页 Micdn 卡片按钮；agent 下载 `micdn.xml` 后交给本机 root oneshot 安装并
  restart，不再 POST `/admin/config`。
- **代理应用**：新增 `proxy:apply` 原语、`POST .../proxy/apply` 和 Project 代理页
  「应用到节点」，按 endpoint `ips` 逐节点触发。
- **不再生成 `<micdn remote>`**：该属性已从 micdn 配置中移除。
- **代理 ZIP bundle**：新增 `GET /api/bashub/config/{project}/proxy-bundle?engine=haproxy|nginx`，
  支持 `cert-dir` 按部署目录生成证书路径；HAProxy bundle 额外包含
  `config/bas-routes.map`，使用 `map_beg` 做最长前缀路由；map 条目按路径字典倒排，
  方便人工检查。
  一次返回 `manifest.json`、`config/haproxy.cfg` 或 `config/nginx.conf`、证书和私钥；
  manifest 记录每个文件的 role、相对路径和 SHA-256。
- **不再生成代理状态页**：HAProxy 删除 `stats socket`、`/status` 和硬编码
  `stats auth`；Nginx 删除 `stub_status` location。状态采集不再由代理配置默认暴露。
- **HAProxy 兼容性**：移除 `ssl-default-bind-ciphers PROFILE=SYSTEM` 等 OpenSSL
  3-only 默认值，并把 map 的 `http-request` 放到 `redirect` 之前，兼容 HAProxy 3.4.1。
- **Micdn 后端**：HAProxy 配置现在会输出 map 中引用的 `backend micdn`，此前只有路由
  条目而没有 backend，reload 后会因未知 backend 失败。
- **完整代理配置**：HAProxy 配置直接内联 backend 和 `use_backend` 规则，不再依赖
  `/var/lib/setline/haproxy` 的 map/片段；Nginx 配置包含完整 upstream 和 location。
- **HAProxy 语法修复**：`bind ... ciphers/protocols` 保留空格，`server` 行补上名字，
  避免 `bundle.pemciphers` 和 `server expects <name>` 错误。
- **HAProxy 兼容默认值**：恢复 `/var/run/haproxy.pid`、HTTPS 下才设置
  `X-Forwarded-Port`、backend 默认 `balance roundrobin`、server 默认 `check`；
  Micdn 固定路径补回 `/blob`、`/static`；`/std/spa` 改由 webapp/www 配置推导。
- **Micdn 路由**：Project 登记 Micdn 服务器后，所有 endpoint 的 bundle 都固定追加
  `/asset`、`/www`、`/maven`、`/npm`、`/native` 等路径，后端端口取 Micdn 的 `listen`。
- **Micdn www 挂载路径**：www 文档的 `mountName`（如 `m/edu/learning`）
  也会作为 micdn 代理路径下发，不再只依赖 webapp 的 `urls`。
- **Micdn 节点字段**：`servers[].adminListen` 改为语义明确的 `servers[].host`；
  代理端口统一取 `micdn.listen`，并提供迁移脚本。`host` 只接受节点地址，填写
  `host:port` 会被拒绝，避免生成 `[host:port]:listen`。SPA 将节点收缩为基础页的
  单个 IP 输入并移除名称；新增 `20261117-01-micdn-server-host-port.sql` 清理历史端口。
- **最长前缀优先**：所有代理路由按路径长度从长到短生成，确保 `/api/edu/exam`
  优先于 `/api/edu`，避免考务请求被泛教学路由截获。
- **管理台下载**：Project 详情页增加代理 ZIP 下载，使用登录会话，不需要 Project key；
  `cert-dir` 让机器 bundle 的证书路径与 basctl 的部署目录一致。
- **私钥状态修复**：`private_key` 不再依赖通用资源查询的列清单，保存私钥后立即返回
  `keySet=true`，重新打开证书页也不会显示“未设置”。
- **证书到期**：保存证书时解析 X.509 `notAfter` 并返回 `certificateNotAfter`；解析失败可在
  证书编辑框手工填写。管理台证书页显示到期时间；Endpoint 列表日常不显示日期，只在
  到期前 30 天于入口列显示 `⚠ 到期日期`。
- **组件目录**：管理台将静态包与文档拆成两个目录，分别搜索和新建，并增加序号、
  自动部署说明。
- **本地 Micdn 仓库**：server.xml 的 `repository` / `snapshot-repo` / `native-repo` 改指 Project
  的本地 micdn（`servers[].host` + `listen`），没有 host 时三个元素都不生成；不再使用 Project 的
  `remoteRepo`。下载 key 缺失时自动生成 `qualifiedName.<随机串>`，同一 Project 的所有 micdn
  节点共用并写入 server.xml/micdn.xml；Micdn 配置页提供「生成/重新生成」下载密钥按钮。
- **区块标题行合并**：Project 详情的「概览」说明、各详情卡片的标题与说明，以及 Micdn 配置/组件目录/绑定编辑器的标题与说明合并到同一行。
- **静态组件详情**：部署表增加 Project Logo，表格样式与构件详情统一，静态组件不显示版本列。
- **标题行合并**：各列表/详情页的标题与灰色说明合并到同一行，返回链接和右侧操作保持同一标题行，减少纵向占用。
- **详情页事实行压缩**：组件、构件、Project 详情的事实项改为“标题在左、内容在右”的横向排列，减少三列卡片的垂直占用。
- **组件版本列**：组件目录列表增加实际版本列；组件详情部署表改用紧凑常规表格并显示真实 jar/npm 版本。
- **仓库启用开关统一**：旧 `declared` 字段在保存时归一化丢弃，启用状态改由项目级 `settings.capabilities` 控制（见 v0.0.9「Micdn 能力」）。
- **Blob 配置移到基础页**：Blob 存储卡片并入「基础」页，移除独立 Blob 页签；不可改的 bucket 身份/目录/公开读取规则写在卡片标题中，只保留上传大小上限。
- **仓库鉴权操作位置**：下载密钥的「生成/重新生成」按钮移到输入框下方。
- **Blob 公开读取固定**：图片同站匿名读取始终开启，移除配置页的开关和说明文案；旧 `publicImages` 字段在下一次保存时归一化丢弃。
- **Blob 身份与目录固定**：Micdn 的 `<bucket name>` 改用 Project 的 `qualifiedName`，不再用显示名；
  Blob 本地目录固定为 `~/blob`，移除配置页的目录输入；旧 `blob.base` 在下一次保存时归一化丢弃。
- **Micdn home 固定**：`micdn.xml` 根属性 `home` 固定为 `~`，maven/npm/native/static/www 的 base 固定为 `~/...`；移除配置页 Home 输入，旧 `home` 在下一次保存时归一化丢弃。
- **Micdn 日志固定**：`micdn.xml` 始终写 `log-file="/var/log/micdn/micdn.log"`，日志级别固定 `info`；移除配置页的日志文件、console 和日志级别选项。
- **Micdn 基础页合并**：Maven / NPM / Native 合并为基础页里的一个紧凑「仓库」区块，
  移除独立页签与 Native 启用开关，上游输入区压缩为两行。
- **NPM 开发版上游固定**：Micdn 开发版上游固定为「开发版上游根地址 + `/npm`」，不再自定义。
- **Micdn 仓库目录固定**：maven/npm/native 的 `base` 不再可配置，始终使用
  `{micdn.home}/maven`、`/npm`、`/native`；`www`/`static` 也固定为 `{micdn.home}/www`、
  `{micdn.home}/asset`。五个本地目录字段和输入框都已移除，旧配置里的 `base` 在下一次保存时被
  归一化丢弃。
- **默认上游恢复**：Maven/NPM 正式版上游 label 旁提供「恢复默认」，填入 central+aliyun /
  npmmirror+npmjs。
- **Native 上游**：下发的 micdn.xml 在配置了开发版上游根地址时写「根地址 + `/native`」上游和下载 token，
  本地 micdn 缺失 native 文件时按路径回源；目录列表仍来自本地。
- **NPM 默认上游**：正式版 remotes 为空时默认 `registry.npmmirror.com` + `registry.npmjs.org`，
  与 Maven 的 central + aliyun 对称。
- **Micdn 默认上游**：bashub 下发的 micdn.xml 在正式版 remotes 为空时写 central + aliyun，
  SNAPSHOT 由配置里的开发版上游根地址加 `/maven` 派生，不在请求时按 origin 猜测。
- **Server 开机自启**：`cfg_servers` 增加 `auto_start`、`wait_for`；server.xml 输出
  `<auto-start>` / `<wait-for>`，管理台服务表单可配置，供 basagent 自动启动本机节点。
- **监控**：延长 agent 日志读取超时，避免大日志或慢磁盘被误判为读取失败。
- **详情页标题行统一**：返回链接移到标题/Project 名称之后，操作按钮保持在标题行最右侧；去掉单独占一行的返回链接，并清理组件/构件详情页重复的返回按钮。
- **BAS 服务表**：Project 详情页的「节点与服务」由分组卡片改为表格，按节点、群集、服务、端口、堆和状态展示；运行中的服务排在前面，已停止的排在后面。
- **监控代理服务状态**：agent 在 `report:health` 上报 `proxyState.haproxy/nginx`；监控摘要按实际服务状态显示「在线 / 已停止 / 节点离线」，不再用 agent 在线代替 haproxy/nginx 运行状态。
- **监控 Micdn 服务状态**：agent 在 `report:os` / `report:health` 上报 `micdn.active`；
  监控摘要和 Project 详情按实际服务状态显示「在线 / 已停止 / 节点离线」，不再把 agent 在线当作
  micdn 在线。
- **监控 Micdn 摘要**：去掉 Micdn 的 `1/1 在线` 重复提示，仅保留状态标签。
- **监控摘要**：Project 标题行保留刷新上报/运行历史/配置，标题下方合一展示 BAS 统计、Micdn
  节点 IP/组件/在线状态与 Reload、代理 IP/引擎版本/状态与 Apply；目标节点未全部在线时禁用操作。
- **代理版本**：节点 `report:os` 上报 `haproxy -v` / `nginx -v`，监控摘要显示对应引擎版本。
- **删除组件清理绑定**：删除 `cdn-components` 时在同一事务里从所有 Project 的
  `project-micdn.components` 中移除该组件，不再留下悬空绑定。
- **修复 reload 误判节点离线**：reload 现在按 Project 的 `qualifiedName` 查找 agent
  （与 `BAS_PRINCIPAL` 和监控登记一致），不再误用显示名称；offline 错误会带上 `@host`。
- **测试**：`dub test` 通过 35 个模块；新增 ZIP bundle、Micdn 路由、最长前缀回归测试，
  并在本机存在 `haproxy` 时用 `haproxy -c` 校验生成的完整配置。

## v0.0.8 (2026-11-07)

- **D 后端替换 JVM/Scala 后端**：新增 `target/d/bashub`，使用模块化 vibe 与 libpq，
  静态资源注册表生成查询计划，保留 PostgreSQL `bas.*` 表结构。
- **能力域 API**：统一到 `/api/bashub/{ems,config,micdn,monitor}`，补齐 JSON:API CRUD、
  CAS 会话、资源授权、CORS、安全响应头和 schema 检查。
- **管理台 SPA**：`packages/web` 提供项目、端点、代理、证书、组件、Micdn、平台特性和
  节点监控页面，并增加节点详情、实例内存、历史聚合与项目级筛选。
- **组件详情**：Micdn 组件目录和组件管理增加详情页，展示基本信息及各 Project 的版本、
  context path 部署情况。
- **配置分发**：输出 `server.xml`、反代配置、证书、setline peers/manifest、Micdn 配置、
  EMS 菜单和主机脚本；证书按 endpoint 拆分，私钥不回显。
- **节点监控**：出站 WebSocket、中继、master 选举、日志读取、实例启停、健康采样和
  180 天运行历史。
- **发行**：deb/rpm 打包、systemd 服务、当前 PostgreSQL schema 与 AUR 包定义。
- **测试**：`dub test` 通过 33 个模块，`pnpm build:web` 通过类型检查和生产构建。

