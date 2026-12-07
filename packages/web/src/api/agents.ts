import { apiClient } from './client'
import { apiPath } from './prefix'

export interface AgentOsInfo {
  name?: string
  id?: string
  versionId?: string
  kernel?: string
  arch?: string
}

export interface AgentCpuInfo {
  cores?: number
  model?: string
  load1?: number
  load5?: number
  load15?: number
}

export interface AgentMemInfo {
  total?: number
  available?: number
}

export interface AgentDiskInfo {
  mount?: string
  total?: number
  available?: number
}

export interface AgentProxySnapshot {
  haproxy?: string
}

export interface AgentMicdnSnapshot {
  active?: boolean
  state?: string
  /** micdn 版本；老 agent 可能不上报。 */
  version?: string
}

export interface AgentProxyState {
  active?: boolean
  state?: string
}

export interface AgentOsSnapshot {
  os?: AgentOsInfo
  cpu?: AgentCpuInfo
  mem?: AgentMemInfo
  disk?: AgentDiskInfo[]
  proxy?: AgentProxySnapshot
  proxyState?: { haproxy?: AgentProxyState }
  micdn?: AgentMicdnSnapshot
}

export interface AgentWebapp {
  id?: string
  uri?: string
  context?: string
  urls?: string[]
  /** 展示标题：hub 按配置里的 webapp → artifact.title 反查后补上，agent 不上报。 */
  title?: string
}

export type AgentDeployAction = 'load' | 'remove' | 'restart'

export interface AgentDeployItem {
  action: AgentDeployAction
  /** 配置侧或运行侧的 GAV；端口差异时为空。 */
  uri?: string
  context?: string
  /** urls / port */
  reason?: string
  configured?: number
  running?: number
}

export interface AgentDeployment {
  state: 'ok' | 'undelivered' | 'restart' | 'unknown'
  items?: AgentDeployItem[]
}

export interface AgentInstance {
  id?: string
  pid?: number
  engine?: string
  httpPort?: number
  started?: string
  /** 进程 RSS（字节）；由 health 巡检补充。 */
  rssBytes?: number
  webapps?: AgentWebapp[]
  /** 服务端按「配置期望 ↔ agent declared ↔ 运行实例」对账后的部署状态。 */
  deployment?: AgentDeployment
  /** 前端合并 `instances` / `declared` 后得到的状态；接口本身只对运行实例给出 `running`。 */
  state?: 'running' | 'stopped' | 'error'
}

export interface AgentBasSnapshot {
  /** 本机正在运行的实例，来自 `server.info`。 */
  instances?: AgentInstance[]
  /** 本机 `server.xml` 声明的实例，实例停止后仍保留，供控制台发起启动。 */
  declared?: AgentInstance[]
}

/** Project 所属机构的展示信息（监控卡片用它当大标题与 Logo）。 */
export interface AgentOrganization {
  name?: string
  title?: string
  shortTitle?: string
  logoUrl?: string
}

/** `GET /api/bashub/monitor/agents/status` 里的一项：一台在线节点此刻的样子。 */
export interface AgentStatus {
  project: string
  /** 后端提供的 org.name.project.name；SPA 不再拼接。 */
  qualifiedName?: string
  /** project 的 JSON:API 主键；用于跳转到配置详情。 */
  projectId?: string
  /** project 的说明（title），监控卡片的大标题。 */
  projectTitle?: string
  /** agent 上报的服务器 IP；同一 project 下用它区分不同机器。 */
  ip?: string
  host?: string
  group?: string
  role?: 'master' | 'follower'
  master?: string
  /** 当前组 LinkMutex（仅 owner 节点携带）。 */
  linkMutex?: AgentLinkMutex
  org?: AgentOrganization
  basctl?: string
  bas?: string
  basHome?: string
  supports?: string[]
  connectedAt?: string
  lastSeenAt?: string
  osAt?: string
  os?: AgentOsSnapshot
  basAt?: string
  basReport?: AgentBasSnapshot
  healthAt?: string
  health?: AgentHealth[]
  /** 最近一份代理后端健康快照；只有代理节点才有。 */
  proxyAt?: string
  proxyAgeSeconds?: number
  proxy?: AgentProxyHealth
}

/** 当前组正在进行的 LinkMutex 连接尝试。 */
export interface AgentLinkMutex {
  owner: string
  target: string
  expiresIn: number
}

export interface AgentHealth {
  id: string
  state: 'running' | 'stopped' | 'error'
  rssBytes?: number
}

/** 代理节点上报的一个后端 server；字段原值来自 HAProxy。 */
export interface AgentProxyServer {
  backend?: string
  name?: string
  addr?: string
  status?: string
  checkStatus?: string
  lastChangeSeconds?: number
}

/** `report:health.proxy`：代理节点所代理的后端健康。 */
export interface AgentProxyHealth {
  endpoint?: string
  available?: boolean
  servers?: AgentProxyServer[]
  truncated?: boolean
}

/** `GET /api/bashub/monitor/agents/summary`：在线列表轮询用的轻量摘要。 */
export interface AgentSummary {
  project: string
  /** 后端提供的 org.name.project.name；SPA 不再拼接。 */
  qualifiedName?: string
  /** project 的 JSON:API 主键；用于跳转到配置详情。 */
  projectId?: string
  /** project 的说明（title），监控卡片的大标题。 */
  projectTitle?: string
  /** agent 上报的服务器 IP；同一 project 下用它区分不同机器。 */
  ip?: string
  host?: string
  group?: string
  role?: 'master' | 'follower'
  master?: string
  org?: AgentOrganization
  basctl?: string
  bas?: string
  supports?: string[]
  connectedAt?: string
  lastSeenAt?: string
  healthAt?: string
  cpu?: AgentCpuInfo
  memoryPercent?: number
  diskPercent?: number
  running?: number
  stopped?: number
  health?: AgentHealth[]
}

/** 一个采样点：同一时刻整个 project 的 server 状态。 */
export interface AgentHistorySample {
  at: string
  servers: Record<string, AgentHealth['state']>
}

export interface AgentHistory {
  project: string
  /** project 的 JSON:API 主键；用于跳转到配置详情。 */
  projectId?: string
  /** project 的说明（title），监控卡片的大标题。 */
  projectTitle?: string
  /** 当前在线 agent 数；0 表示最后采样后节点已离线。 */
  onlineAgents?: number
  from: string
  to: string
  days: number
  samples: AgentHistorySample[]
}

export interface AgentLogWindow {
  total: number
  from: number
  to: number
  lines: string[]
}

/** SSE `lines` 事件：`reset=true` 时替换窗口，否则追加。 */
export interface AgentLogEvent extends AgentLogWindow {
  reset?: boolean
}

export type AgentServiceAction = 'start' | 'stop' | 'restart'

export interface AgentServiceResult {
  state: 'running' | 'stopped'
  pid?: number
}

export async function listAgents(project?: string): Promise<AgentStatus[]> {
  const result = await apiClient.getPlain<{ agents?: AgentStatus[] }>(
    apiPath('monitor', '/agents/status'),
    project ? { query: { project } } : undefined,
  )
  return result.agents ?? []
}

/** 在线列表轻量摘要：不带 OS 全量、webapps 和部署明细。 */
export async function listAgentSummaries(): Promise<AgentSummary[]> {
  const result = await apiClient.getPlain<{ agents?: AgentSummary[] }>(apiPath('monitor', '/agents/summary'))
  return result.agents ?? []
}

/** 同一代理节点 IP 上的一个端点。 */
export interface EndpointRef {
  name: string
  domain?: string
}

/** 一个代理节点 IP 的健康：在线时来自 agent，离线时来自最后一次入库的快照。 */
export interface EndpointHealthNode {
  ip: string
  online: boolean
  sampledAt: string
  ageSeconds: number
  stale: boolean
  /** 该 IP 上登记的所有端点；多个端点共用同一份 HAProxy 状态。 */
  endpoints: EndpointRef[]
  available: boolean
  servers: AgentProxyServer[]
  truncated?: boolean
}

/** `/monitor/agents/{project}/endpoints`：按代理节点 IP 合并端点与后端健康。 */
export async function getProjectEndpointHealth(project: string): Promise<EndpointHealthNode[]> {
  const result = await apiClient.getPlain<{ nodes?: EndpointHealthNode[] }>(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/endpoints`),
  )
  return result.nodes ?? []
}

/** 读取节点的半年运行历史：一次取回 project 的原始采样，按 server 聚合由页面完成。 */
export async function readAgentHistory(
  project: string,
  options: { days?: number } = {},
): Promise<AgentHistory> {
  const query: Record<string, string> = { days: String(options.days ?? 180) }
  return apiClient.getPlain<AgentHistory>(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/history`),
    { query },
  )
}

/** 目标 agent 的查询参数：同一 project 有多台在线 agent 时必填（值为 `/agents/status` 里的 `ip`）。 */
function agentQuery(agent?: string): string {
  return agent ? `?agent=${encodeURIComponent(agent)}` : ''
}

/** 要求在线节点立刻上报一次；202 只表示指令已入队，快照随后到达。 */
export async function requestAgentReport(project: string, agent?: string): Promise<void> {
  await apiClient.post(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/report`) + agentQuery(agent),
    {},
  )
}

/** 请求在线节点立即采样；project 省略时所有在线 project 各一次，服务端按 project 限流。 */
export async function requestAgentHealth(project?: string): Promise<void> {
  const path = project ? `/agents/${encodeURIComponent(project)}/health` : '/agents/health'
  await apiClient.post(apiPath('monitor', path), {})
}

/** 让节点启停一个实例；接口等到 agent 执行完才返回最终状态。 */
export async function serviceAgentInstance(
  project: string,
  instance: string,
  action: AgentServiceAction,
  agent?: string,
): Promise<AgentServiceResult> {
  const document = await apiClient.post<AgentServiceResult>(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/service/${action}`) + agentQuery(agent),
    { instance },
  )
  if (!document.data) throw new Error('节点未返回服务状态')
  return document.data
}

export function readAgentLog(
  project: string,
  instance: string,
  from?: string,
  to?: string,
  tail?: number,
  agent?: string,
): Promise<AgentLogWindow> {
  const query: Record<string, string> = { instance }
  if (from?.trim()) query.from = from.trim()
  if (to?.trim()) query.to = to.trim()
  if (tail && tail > 0) query.tail = String(tail)
  if (agent) query.agent = agent
  return apiClient.getPlain<AgentLogWindow>(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/log`),
    { query },
  )
}

/**
 * 打开日志跟随流。认证靠同源 cookie；`resolveUrl` 仍会在跨域部署时追加 `URP_SID`。
 * 事件由浏览器自动重连，并带上 `Last-Event-ID`，服务端会从下一条继续。
 */
export function followAgentLog(
  project: string,
  instance: string,
  tail = 200,
  agent?: string,
): EventSource {
  const query: Record<string, string> = { instance, tail: String(tail) }
  if (agent) query.agent = agent
  const url = apiClient.resolveUrl(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/log/follow`),
    { query },
  )
  return new EventSource(url, { withCredentials: true })
}

/** 读取 basagent 自身的 console 日志；窗口参数与实例日志相同，但没有实例名。 */
export function readAgentOwnLog(
  project: string,
  from?: string,
  to?: string,
  tail?: number,
  agent?: string,
): Promise<AgentLogWindow> {
  const query: Record<string, string> = {}
  if (from?.trim()) query.from = from.trim()
  if (to?.trim()) query.to = to.trim()
  if (tail && tail > 0) query.tail = String(tail)
  if (agent) query.agent = agent
  return apiClient.getPlain<AgentLogWindow>(
    apiPath('monitor', `/agents/${encodeURIComponent(project)}/agent-log`),
    { query },
  )
}
