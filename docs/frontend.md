# 前端工程说明（packages/web、packages/mobile）

仓库有两个互相独立的 Vite + Vue 3 SPA：PC 管理台 `packages/web`（基址 `/bashub/`，TDesign 桌面组件）
与手机端监控 `packages/mobile`（基址 `/m/bashub/`）。两者各自构建、各自部署，共用 D 后端（只提供
JSON:API）与同一套 CAS 会话。

## 依赖管理

仓库根目录是 pnpm workspace，**禁止使用 npm / yarn**（`scripts/check-pnpm.cjs` 会在 install 时拦截）。

```bash
pnpm install              # 安装依赖（根 + packages/*）
pnpm dev:web              # PC 本地开发，vite --host 0.0.0.0
pnpm dev:mobile           # 手机端本地开发，vite --host 0.0.0.0
pnpm typecheck            # 两个 SPA 的类型检查（pnpm -r typecheck）
pnpm build:web            # PC 产物到 packages/web/dist
pnpm build:mobile         # 手机端产物到 packages/mobile/dist
pnpm run package          # 两个前端 build + 打包 → packages/*/release/*.zip
pnpm --filter @beangle/bashub-web package   # 只打 PC 包（release/bashub-web.zip）
```

## 依赖约定：`@beangle/ems-app`、`@beangle/bui-vue` 都跟正式版

登录会话、运行时配置、请求客户端、微前端生命周期、门户 UI 同步与 PC 壳层（`AppShell`）都来自 `beangle/ems` 的 `packages/ems-app`，
表格组件来自 `beangle/bui-vue`。两者都跟**已在 npmjs 发布的正式版**，按包正常解析，不用 `link:`：

```json
"@beangle/ems-app": "^0.0.2",
"@beangle/bui-vue": "^0.0.5"
```

只有需要联调上游还没发布的改动时，才临时把版本号换成开发预览版（如 `"@beangle/ems-app": "0.0.3-dev.<UTC 时间戳>"`，
由 ems 仓库的 `pnpm release:dev` 发布到本地 registry），联调完换回正式版。

`link:` 会把源码/构建产物路径透到本仓库，逼着应用侧加源码别名、`server.fs.allow`、重复 Vue 实例之类的耦合；
两种版本号走的解析路径一样（`exports` 到 `dist` + `styles/`），只是版本号来源不同。`ems-app` 声明的 `bui-vue`
区间要跟本仓库对齐，升级时两处一起改，pnpm 才会去重成一份；否则 `ems-app` 自带嵌套副本，
`AppShell` 里的 `SideNav` 与页面用的 `DataGrid` 分属两个实例。

`@beangle/*` 的正式版发到 npmjs 后，本地 registry **不会自动跟上**：packument 一旦落盘就本地优先，
代理只补本地缺失的包。把 tgz 交给 `micdn install` 装进去即可（版本、`dist-tags` 与 `time` 并入已有 packument，
已有的开发版条目不受影响）：

```bash
npm pack @beangle/bui-vue@0.0.5 --registry https://registry.npmjs.org
micdn -f <micdn.xml> install ./beangle-bui-vue-0.0.5.tgz

npm pack @beangle/ems-app@0.0.2 --registry https://registry.npmjs.org
micdn -f <micdn.xml> install ./beangle-ems-app-0.0.2.tgz
```

仓库根 `.npmrc` 把 `@beangle`、`@openurp` 作用域指向本地 registry（读取匿名可用，不含密钥，可提交）：

```ini
@beangle:registry=http://localhost/npm/
@openurp:registry=http://localhost/npm/
```

**发布用的 token 不放这里**（本文件要提交、且被 `.gitignore` 白名单放开）：token 属于用户级密钥，
写进 `~/.npmrc`，一行一个 registry，host+path 必须与发布地址逐字一致（含结尾 `/`，`localhost` 与
`127.0.0.1` 算两个 registry）：

```ini
//localhost/npm/:_authToken=<token>
//127.0.0.1:8080/npm/:_authToken=<token>
```

CI 里换成密钥变量插值（npm/pnpm 会展开 `${...}`），不要提交真实 token：
`//<host>/<path>/:_authToken=${NPM_TOKEN}`。排查：`npm whoami --registry http://localhost/npm/` 能认人即通；
发布报 E401 基本都是 host+path 没对上。

升级联调循环（先改库、发新版本，再让本仓库跟上）：

```bash
(cd ../ems/packages/ems-app && pnpm publishLocal)  # bui-vue 走 ~/bin/npm-release.sh，发完再 micdn install 进本地 registry
pnpm add @beangle/ems-app@dev                      # 按本地 registry 的 dev 标签解析并写回精确版本号
pnpm add @beangle/bui-vue@^0.0.5                   # 正式版直接写区间
```

发布脚本细节见 `ems-app/scripts/publish-local.sh`（构建 → 临时写版本号 → 发 `--tag dev` → 复原 `package.json`；
`DRY_RUN=1` 可只打印目标 registry）。

`src/auth.ts` 是唯一的接线点：创建 `runtimeConfig` 与 `auth`，并暴露 `loadRuntimeConfig()` /
`initializeAuth()`。运行时配置来自 `/api/bashub/ems/configs.json`，按 ems-app 的约定只含 `ems_base`（外加 `app_name`/`logoUrl`），CAS 地址由 ems-app 在 `ems_base` 后拼接 `/cas`。`/api/bashub/ems/sessions/logout` 由 `logoutUrl` 选项指定。

## 环境变量（Vite）

| 变量 | 用途 |
|---|---|
| `VITE_APP_BASE` | 部署前缀，默认 `/bashub/`，须与 web 服务器部署目录一致 |
| `VITE_API_BASE` | 开发环境后端 origin，dev server 用它把同源 `/api` 代理到后端 |
| `VITE_CAS_*` | 可选的 CAS 构建期兜底；正常由 `configs.json` 的 `ems_base` 推导 |

生产环境默认走同源相对路径，由 web 服务器把 `/api` 反代到 D 后端；SPA 的 history 路由需 fallback 到 `index.html`。

## 组件与样式

- TDesign 组件按需引入：`unplugin-vue-components` + `TDesignResolver`（见 `vite.config.ts`），模板里直接写 `<t-*>`；`components.d.ts` 由该插件生成，需提交。PC 用 `library: 'vue-next'`（`tdesign-vue-next`），手机端用 `library: 'mobile-vue'`（`tdesign-mobile-vue`，样式入口 `dist/tdesign.css`）。
- 该按需引入只改写本应用的模板，覆盖不到库产物：`@beangle/bui-vue` 的 `DataGrid` 用 `resolveComponent('t-table')` 这类运行时名字取组件，
  必须在 `main.ts` 里显式全局注册它用到的 button/checkbox/input-number/loading/option/popup/select/table，
  否则表格只剩工具条与「1-30 of N」分页，不渲染表头与数据行。
- 表格用 `@beangle/bui-vue` 的 `DataGrid`（显式 import），样式入口 `@beangle/bui-vue/styles/data-grid.css`。
- 表格色板（`--bui-gridbar-bg`/`--bui-grid-header-bg`/`--bui-grid-row-hover-bg`/`--bui-grid-row-selected-bg` 等，
  经典 BUI 同名变量）由 bui-vue 自带缺省值（浅色 + `[theme-mode="dark"]` 深色），**应用侧不要再重复声明**；
  否则「已选择 N 条」提示条、行悬停会退化成中性灰。门户色板仍可通过 ems-app 的 `applyPaletteVars()` 覆盖其中同名变量。
- DataGrid 工具条按钮用默认的 `variant: 'text'`（无边框文本 + 悬停底色），与经典 BUI 的 `.toolbar-item`、exam 一致；
  不要传 `variant: 'outline'`，那会变成带边框的盒子按钮。
- 壳层样式由 `@beangle/ems-app/dist/index.css` 提供，`src/styles.css` 只保留业务面板样式。
- 侧栏菜单由 `@beangle/ems-app` 的 `AppShell` 渲染，菜单本体是 `@beangle/bui-vue` 的 `SideNav`
  （规格取自 EMS 门户侧栏，即 ems-shell 的 AdminLTE `nav-sidebar`）：扁平项无圆角无选中底色，
  顶级项左侧 3px 透明边框、激活或含激活子项时染主色，子级整层缩进 0.5rem 且文字转灰。
  样式入口 `@beangle/bui-vue/styles/side-nav.css` 必须在 `main.ts` 引入（bui-vue 的样式一律单独引出）；
  几何/色板走 `--bui-side-nav-*`，`AppShell` 已把 `--appshell-sidebar-*` 映射过去，宿主仍只需覆盖后者。
  分组按手风琴展开（同一时刻只展开含当前条目的分组，点其它分组标题时收起前一个），窄屏由 AppShell
  的 `matchMedia('(max-width: 900px)')` 传 `collapsed`，只留图标。
- 左栏查询面板的规格（面板内边距、60px 标签列、28px 控件、查询按钮）由 `@beangle/bui-vue/styles/query-form.css`
  提供，工作台外框/栅格由 `styles/workbench.css` 提供，两者都在 `main.ts` 引入；应用侧只用
  `--bui-query-*`/`--bui-*` 变量覆盖色板（含 `[theme-mode='dark']`），不要重写几何。
- 列表页「新建/编辑」统一进入 `ResourceFormView` 全页表单；普通详情从列表数据锚点打开
  `ResourceDetailPanel` 抽屉，跨实体/长关系的复杂详情使用专用路由。抽屉不再承载复杂编辑。
  表单使用 `t-form`、`label-align="top"`、`required-mark-position="right"`，字段放进
  `.form-page-grid`（短字段默认两列，`formColumns: 3` 的资源用三列；多行控件占整行），底部固定操作栏；`requiredMark`/`requiredMarkPosition`
  是两个 prop，不要写成 `required-mark="right"`。字段说明用 `<template #help>`。
  FormItem 常驻 DOM，给 model 赋空值会触发 TDesign「值变化即校验」，因此表单绑定
  `:show-error-message="showErrors"`，打开时 false、首次提交前置 true。

## 页面组织

- 资源页是元数据驱动的：`src/resources/index.ts` 声明每个资源的 `path`/`type`/`fields`/`filters`/`tools`，
  `src/views/ResourceListView.vue` 据此渲染 DataGrid、查询、增删改与批量动作；`src/router`、`HomeView`
  仍由同一份 schema 生成。侧栏菜单固定在 `StandaloneShell.buildMenus()`，按「配置与监控 / 配置管理 / 应用管理」
  三组组织，新增资源页后如需出现在菜单中要显式登记。「项目总览」入口为 `/monitor/overview`，
  汇总所有 Project 的健康状态；「在线监控」仍按单 Project 查看节点详情。
  字段列宽用 `field.width`：数字按 px（如顺序号 100、菜单启用列 80、菜单名称列 200），字符串按百分比。
- 查询条件渲染在左侧 `aside.query-panel`（对齐 exam 的 `data-workbench` 布局），字段来自 `schema.filters`：
  `ref`/`select`/`boolean` 用下拉，`number` 用数字框，其余用文本框（回车即查）。
- 每个 schema 必须声明 `alias`（后端实体简单名，如 `webapp`/`menu`）：列表 filter 会拼成
  `filter[<alias>.<属性>]`，后端 `QueryHelper` 只认这个带别名前缀的写法；引用字段缺省用 `key.id`，
  需要打到关联对象属性（如 `artifact.artifactId`、`entry.name`）时用 `filterKey` 指定。
- 引用列缺省按 `ref.labelFields` 组合展示（下拉选项也用它）；只想展示关联的某个属性时给该列加
  `cell: { type: 'join', fields: ['<关联名>.<属性>'] }`（如菜单的「使用资源」只列 `resources.title`，
  不显示资源名那种 `/setting/config.action` 的权限串，与旧 `menu/list.ftl` 一致）；
  `join` 走列表 `include` 回来的关联数据，字段本身仍按 `refs` 参与表单与 include。多个字段用
  `separator` 连接，空值自动跳过（如菜单的「入口地址」= `entry.name` + `?` + `params`）。
- 顶部栏的全局 Project 选择器是当前配置的唯一入口（原 `ProjectHelper` + cookie `current_project_id` 的前端对等物，见 `src/current-project.ts`）：
  查询条件里有 `ref`→`projects` 字段的资源视为**配置作用域**（当前是群集管理/主机管理/应用部署），
  打开页面时该查询条件自动填成记忆的配置，用户在查询条件里选中的配置会写回记忆（存 localStorage
  `bashub.current_project_id`），切到同类页面继续沿用；新建表单里的配置字段也默认取记忆值。
  空值不覆盖（与旧 `ProjectHelper.remember` 一致，清空条件=看全部，不会抹掉记忆）；记忆的配置若已被删除，
  加载选项后会被丢弃，避免下拉框显示裸 id。宿主/门户下发的 `?contextProjectId=<id>` 优先级最高
  （参数名沿用 ems-app 的 `EMS_URL_PARAMS.contextProjectId`）。`refs`→projects（如静态组的「针对配置」）不算，
  artifact 的「所属项目」与 engine 的「配置」是可空选项、不参与记忆。
- 必填查询条件（菜单管理的「应用」，`filters` 里标 `required: true`）：**未选定时不发列表请求**，
  数据区只显示「请先选择应用」，避免空条件把全量菜单拉回来（原 `MenuAction.indexSetting` 也是先选应用再加载）。
  默认值优先取记忆：URL 显式给的查询条件优先级最高，其次是 localStorage 里上次选的应用
  （键 `bashub.filter.<schema key>.<字段 key>`，本页即 `bashub.filter.menus.app`，对应旧 cookie `menu.app.id`），
  记忆值若已不在下拉选项里（应用被删）会被丢弃；只有唯一选项时直接选中它。
  导出/导入 XML 按钮同样以「应用已选」为前置条件。
- 服务是群集的从属资源，不再提供独立路由：在群集编辑抽屉内用内嵌服务表维护，
  主机下拉限定当前 Project；原 `/config/servers` 页面已移除。
- 平台功能详情页 `/config/platform-features/:id`（`PlatformFeatureDetailView.vue`，对应原 `platformFeature/info.ftl`）：
  卡片墙由 `schema.cardLink` 指过来（卡片点击进详情，不再开抽屉），页面里功能自身「修改」就地编辑，
  每个平台一份脚本就地查看/修改、就地保存与删除，标题栏右侧「增加脚本」追加一行编辑态。
  脚本按 `filter[platformFeatureScript.feature.id]=<id>` 拉取（别名即实体简单名），平台下拉取
  `/api/bashub/config/platforms`；写入走 JSON:API 的
  `POST/PATCH/DELETE /api/bashub/config/platform-feature-scripts`。该资源因此**没有独立列表页**，
  SPA 里也不再有对应的 schema。
- Project 详情页 `/config/projects/:id`（`ProjectDetailView.vue`）：从配置列表的名称链接进入，
  左侧导航切换概览、Haproxy、Setline、证书、BAS 服务与 Micdn，右侧以卡片展示配置和关联资源；
  `?section=setline` 等查询参数可直达对应分区。
- 资源列表保持原有页签组织方式，页签组路由带能力域前缀：
  `/config/org-config`、`/config/platform-ops`、`/config/farm-hosts`、`/ems/app-config`、
  `/ems/menu-config`。组内每个页签仍调用对应资源的 `config` / `ems` API；独立资源只有未入组的
  `engines`、`artifacts`、`webapps` 和从属页面 `servers`。Micdn 编辑分成
  `/micdn/projects/:id/config`（项目级设置）与 `/micdn/projects/:id/deploy`（节点部署，
  一个 Project 可有多份配置；旧地址 `/micdn/projects/:id` 跳到部署页），组件目录用
  `/micdn/components`，监控使用 `/monitor/agents`。
  旧的无域页签组路径和资源独立页面入口都不注册，也没有重定向。

## 手机端监控与部署（独立 SPA）

手机端不在 `packages/web` 内，而是平级的 `packages/mobile`：独立 `package.json`、`vite.config.ts`、
`index.html`、router 与构建产物，部署在 `/m/bashub/`（`VITE_APP_BASE` 控制）。PC 的壳层、路由与页面
完全不参与手机端渲染，`packages/web` 不引用任何手机端文件。

- 认证与请求：`packages/mobile/src/auth.ts` 用与 PC 相同的 `@beangle/ems-app` 创建运行时配置和
  `createEmsAuth`；请求走同一套 `EmsJsonApiClient`，依赖同源 CAS cookie，不保存第二套 token。
  `configs.json`、`sessions` 与监控端点两端口径一致；部署页另用只读的
  `GET /api/bashub/ems/authorizations?checks=resource:action,...` 询问「当前会话能不能做」，不自建权限模型。
- 路由：`/` 项目列表、`/projects/:project` 项目概览、`/projects/:project/nodes` 节点、
  `/projects/:project/instances/:instance` 实例、`/deploy` 部署首页、`/deploy/projects/:project`
  项目部署、`/components` 组件列表、`/components/:artifact` 组件详情、`/me` 我的。
  公开 URL 为基址 + 上述路径（例如 `/m/bashub/deploy`、`/m/bashub/components`）。
- `MobileShell` 只负责布局：顶部固定当前项目（监控下点击回 `/`、部署下点击回 `/deploy`）、底部固定
  “监控 / 部署 / 组件 / 我的”；概览、节点作为监控内的层级，部署与组件作为独立工作区，并复用 `auth` 的登录/退出。
- 项目上下文只由 URL 的 `:project`（配置 `qualifiedName`）决定，不读写 PC 的
  `current_project_id`，也不提供全局 Project 下拉；刷新、深链和浏览器返回都保持当前项目。
- 页面分工：`MobileProjectsView`（项目列表，合并 `/config/projects` 与 `/agents/summary`）、
  `MobileOverviewView`（当前项目健康与节点资源条，30 秒可见轮询）、`MobileNodesView`
  （节点卡片、实例、节点立即刷新与 agent 日志）、`MobileServerEventsView`（按 Project/实例查看手工启停事件）、`MobileInstanceView`（实例状态、30/180 天历史、启停记录、
  实例日志与跟随、启停）、`MobileManageView` / `MobileManageProjectView` / `MobileManageAppView`（部署：整库汇总待升级与到期证书、
  项目内列表与新增、卸载、点应用进详情页改组件/上下文/代理点/版本/部署目标或卸载部署（项目页可新增部署；版本候选来自 `/config/artifacts/{id}/versions`，也可手输；
  上下文与代理点绑定，填了上下文必须选代理点；换组件只列当前项目或通用组件）、只读证书状态；组件版本刷新只在 PC 组件详情做单组件刷新，批量由后台周期任务做）、
  `MobileComponentListView` / `MobileComponentView`（组件：列表顶部分段切换「定制组件 / 通用组件」，定制按项目分组带 Logo、通用平铺，组内按 groupId → artifactId 排序并支持搜索，
  详情展示定义字段与各 Project 的部署情况并可 PATCH 编辑（字段随打包类型收窄：jar/war 无平台/分类器/可执行文件，tar.gz 无解析/JSP/WebSocket），部署行跳部署详情）、`MobileMeView`（用户、登录/退出）。
- 部署状态对账：服务端用 agent 上报的 `declared`（已下发的 server.xml）与 `instances`（运行态）对照 hub 配置，给运行实例补 `deployment`；实例页显示「待重启/待加载/待删除/未下发」，配置一致的停止实例不额外提示；项目概览汇总「N 个实例配置待生效」，只提示不自动重启。判定粒度是 server（重启单位），离线节点只能标未知；停止且配置一致的实例按 ok 处理。完整操作说明见 [monitoring.md](monitoring.md)。
- 部署边界：只读配置现状 + 三个写端点（`POST webapps` 新增、`PATCH webapps/{id}` 只改 `artifact`/`contextPath`/`version`/`targets`/`endpoints`、`DELETE webapps/{id}` 卸载部署，
  `urls`/`libs`/`unpack`/`enabled` 仍只在 PC 改）。可升级判定用
  后端 `present` 的 `updatable`，前端不重算版本；证书只展示公钥到期日，不读私钥；不提供 reset-key、
  bundle 下载、跨项目批量；升级、换组件/上下文都只改配置并通知在线节点重新拉取，不触发重启（提示「重启实例后生效」），
  改上下文或代理点后还需在监控页重载代理配置才会下发，也不承诺已部署。写操作先问能力
  （`/ems/authorizations`），无权限或能力查询失败时隐藏按钮并说明，不靠前端猜角色。组件页同理：
  只读 `artifacts` 列表/详情 + `PATCH /config/artifacts/{id}` 一个写端点，不新建、不删除、不刷新最新版本。
- 启停记录：PC 在线节点页每个 Project 卡有「启停记录」，实例详情展示该 server 最近 20 条手工启停事件；数据来自 `bas.mon_server_events`，含操作人、操作人 IP 与结果。
- 多 agent：实例启停、实例日志、agent 日志、节点立即刷新都显式传 `?agent=<ip>`；实例页缺少 agent
  且同项目有多台在线节点时先给出节点选择，不调用会 409 的歧义接口。
- 日志先读尾部再按需跟随；`useAgentLog` 统一处理 `reset`、错误状态与卸载时的流关闭。维护操作用
  二次确认、执行中禁用与错误详情（含后端 `logTail`），最长覆盖后端 120 秒等待。
- PWA：`vite-plugin-pwa` 生成 `manifest.webmanifest`、`sw.js` 与图标；只预缓存应用壳，
  `/api` 永远走网络；新版本通过页面确认框提示刷新。“我的”在 Android 触发
  `beforeinstallprompt` 时显示“安装到桌面”，iOS 需用 Safari 的“添加到主屏幕”。
  部署必须 HTTPS，且 `index.html`、`manifest.webmanifest`、`sw.js` 设 `no-cache`。
- 手机布局契约：`viewport-fit=cover` + `env(safe-area-inset-*)` + `100dvh`，底部导航与列表行保持 44px，正文按钮用 TDesign 紧凑尺寸，
  卡片/列表替代宽表，操作常驻不依赖 hover；样式集中在 `packages/mobile/src/mobile.css`。
  手机端使用 TDesign Mobile Vue 的 TabBar/Grid/Cell/Search/Progress/Empty/Loading/Button/Tag/Dialog 与自身 CSS，不引入桌面端 `tdesign-vue-next`，也不引入 `@beangle/bui-vue` 的 DataGrid/AppShell 样式。
- 部署：服务器把 `/m/bashub/` 指向 `packages/mobile/dist` 并做 history fallback；CAS 的 service
  白名单需要包含 `/m/bashub/`；`/api` 与 PC 共用同一后端和会话 cookie。
- 自动验收只覆盖路由、类型、生产构建与静态布局契约；真实手机登录态、触控与横竖屏体验由负责人
  按 [`frontend-routes.md`](frontend-routes.md) 的手机端表格做人工 UAT，自动通过不代表真机已验证。

## 接口

接口契约见 [`docs/frontend-api.md`](frontend-api.md)；各前端路由与后端 API 的逐页对应见
[`docs/frontend-routes.md`](frontend-routes.md)。
