<template>
  <section class="page-panel agent-page">
    <t-alert v-if="error" theme="error" :message="error" class="agent-alert" />

    <section v-if="topology.length" class="topology-compact">
      <span class="topology-compact__title">组网中继</span>
      <div v-for="item in topology" :key="item.group" class="topology-compact__row">
        <span class="topology-compact__group">{{ item.group }}</span>
        <span class="topology-compact__link">
          {{ item.linkMutex?.owner }} → {{ item.linkMutex?.target }}
        </span>
        <span class="topology-compact__ttl">{{ item.linkMutex?.expiresIn }}s</span>
      </div>
    </section>

    <div v-if="!loading && agents.length === 0" class="agent-empty">
      <t-empty description="没有在线节点，请先在生产机启动 basctl agent。" />
    </div>

    <div v-else class="agent-grid">
      <section v-for="group in visibleGroups" :key="group.project" class="agent-group">
        <div class="agent-card-head">
          <div class="agent-identity">
            <div class="agent-title-row">
              <div class="agent-name">
                <img
                  v-if="groupLogo(group)"
                  class="agent-org-logo"
                  :src="groupLogo(group)"
                  :alt="groupOrgTitle(group)"
                  @error="markLogoFailed(group.project)"
                />
                <div ref="projectPickerEl" class="project-picker">
                  <button
                    type="button"
                    class="project-picker__trigger"
                    :aria-expanded="projectPickerOpen"
                    aria-haspopup="listbox"
                    @click="projectPickerOpen = !projectPickerOpen"
                  >
                    <span class="project-picker__label">{{ groupHeading(group) }}</span>
                    <ChevronDownIcon class="project-picker__chevron" :class="{ 'is-open': projectPickerOpen }" />
                  </button>
                  <div v-if="projectPickerOpen" class="project-picker__menu" role="listbox" aria-label="选择监控项目">
                    <button
                      v-for="option in projectOptions"
                      :key="option.value"
                      type="button"
                      class="project-picker__option"
                      :class="{ 'is-selected': option.value === selectedProject }"
                      role="option"
                      :aria-selected="option.value === selectedProject"
                      @click="chooseProject(option.value)"
                    >
                      <span>{{ option.label }}</span>
                      <CheckIcon v-if="option.value === selectedProject" class="project-picker__check" />
                    </button>
                  </div>
                </div>
                <t-tag theme="success" variant="light">{{ group.agents.length }} 个 agent</t-tag>
                <span v-if="groupQualifiedName(group)" class="agent-project">{{ groupQualifiedName(group) }}</span>
              </div>
              <div class="agent-actions">
                <t-button
                  size="small"
                  variant="outline"
                  :loading="refreshing"
                  title="立即让当前 Project 的 agent 重新上报，并刷新状态"
                  @click="refreshNow"
                >
                  刷新并上报
                </t-button>
                <t-button size="small" variant="outline" @click="goHistory(group.project)">运行历史</t-button>
                <t-button size="small" variant="outline" @click="goEvents(group.project)">启停记录</t-button>
                <t-button
                  v-if="group.agents[0]?.projectId"
                  size="small"
                  variant="outline"
                  @click="goProject(group.agents[0].projectId)"
                >
                  配置
                </t-button>
              </div>
            </div>
          </div>
        </div>

        <div class="agent-summary">
          <div class="summary-section">
            <span class="summary-label">BAS</span>
            <strong>
              {{ agentGroupRunning(group) }} 运行
              <template v-if="agentGroupStopped(group) > 0"> / {{ agentGroupStopped(group) }} 停止</template>
            </strong>
            <span class="summary-meta">{{ group.agents.length }} 个节点</span>
          </div>

          <div class="summary-section">
            <span class="summary-label">Micdn</span>
            <strong class="summary-address" :title="micdnHosts.join(', ')">{{ micdnHosts.join(', ') || '未登记' }}</strong>
            <span class="summary-meta">
              {{ configOpsLoading ? '读取中…' : `${micdnConfigCount} 份配置 · ${micdnComponentCount} 个组件 · ${micdnVersionText}` }}
            </span>
            <t-tag
              size="small"
              :theme="micdnHosts.length === 0 ? 'default' : micdnAllRunning ? 'success' : 'warning'"
              variant="light"
            >
              {{ micdnStatusLabel }}
            </t-tag>
            <t-button
              size="small"
              variant="outline"
              :loading="micdnReloading"
              :disabled="!micdnHosts.length || !micdnAllOnline"
              @click="confirmReloadMicdn"
            >
              Reload
            </t-button>
          </div>

          <div class="summary-section summary-section--proxy">
            <span class="summary-label">Proxy</span>
            <strong class="summary-address" :title="proxyHosts.join(', ')">{{ proxyHosts.join(', ') || '未登记' }}</strong>
            <span class="summary-meta">
              {{ proxyEngineLabel }}{{ proxyVersionText ? ` ${proxyVersionText}` : '' }}{{ proxyBackendSummary ? ` · ${proxyBackendSummary}` : '' }}
            </span>
            <t-tag
              size="small"
              :theme="proxyHosts.length === 0 ? 'default' : proxyAllRunning ? 'success' : 'warning'"
              variant="light"
            >
              {{ proxyStatusLabel }}
            </t-tag>
            <t-tag v-if="proxyBackendWarning" size="small" theme="warning" variant="light">
              <template #icon><ErrorCircleFilledIcon /></template>
              {{ proxyBackendWarning }}
            </t-tag>
            <t-button size="small" variant="outline" :disabled="!proxyHosts.length" @click="proxyHealthVisible = true">
              健康
            </t-button>
            <t-button
              size="small"
              variant="outline"
              :loading="proxyApplying"
              :disabled="!proxyHosts.length || !proxyAllOnline || !proxyEngineValid"
              @click="confirmApplyProxy"
            >
              应用
            </t-button>
          </div>
        </div>
        <p v-if="configOpsError" class="summary-error">{{ configOpsError }}</p>

        <div class="ip-cards">
          <article v-for="agent in group.agents" :key="agentKey(agent)" class="ip-card">
            <header class="ip-card__head">
              <div class="ip-card__title">
                <strong class="ip-card__ip">{{ agent.ip || agent.host || '-' }}</strong>
                <span v-if="agent.host" class="ip-card__host">{{ agent.host }}</span>
                <t-tag size="small" theme="success" variant="light">在线</t-tag>
                <span class="ip-card__os">{{ osText(agent) }}</span>
              </div>
              <span class="ip-card__count">{{ runningOf(agent) }} 运行 / {{ stoppedOf(agent) }} 停止</span>
            </header>

            <div class="ip-card__body">
              <div class="ip-card__servers">
                <div v-if="agentInstances(agent).length === 0" class="agent-muted">暂无已声明实例</div>
                <div v-else class="instance-table-wrap">
                  <table class="instance-table">
                    <thead>
                      <tr>
                        <th class="instance-col-index">序号</th>
                        <th>Server</th>
                        <th>状态</th>
                        <th class="instance-col-port">端口</th>
                        <th class="instance-col-memory">内存</th>
                        <th>应用</th>
                        <th class="instance-col-actions">操作</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr
                        v-for="(instance, index) in agentInstances(agent)"
                        :key="instance.id || instance.pid"
                      >
                        <td class="instance-index">{{ index + 1 }}</td>
                        <td class="instance-name" :title="instance.id || '-'">
                          <div class="instance-name__stack">
                            <t-tag
                              v-if="instance.deployment && instance.deployment.state !== 'ok'"
                              size="small"
                              variant="light"
                              :theme="deployStateTheme(instance)"
                            >{{ deployStateText(instance) }}</t-tag>
                            <router-link
                              v-if="instance.id"
                              class="instance-name-link"
                              :to="serverDetailPath(agent, instance)"
                            >{{ instance.id }}</router-link>
                            <span v-else>—</span>
                          </div>
                        </td>
                        <td>
                          <div
                            class="instance-status"
                            :class="`is-${instanceStatusKind(instance)}`"
                            :title="instanceStateLabel(instance)"
                            :aria-label="instanceStateLabel(instance)"
                          >
                            <span class="instance-state-dot"></span>
                          </div>
                        </td>
                        <td>{{ instance.httpPort ?? '-' }}</td>
                        <td class="instance-memory">{{ instanceMemory(instance) }}</td>
                        <td class="instance-apps">
                          <template v-if="(instance.webapps ?? []).length">
                            <div
                              v-for="app in instance.webapps"
                              :key="app.id || app.uri"
                              class="instance-app"
                            >
                              <code>{{ app.context || '/' }}</code>
                              <span v-if="app.title" class="instance-app-title">{{ app.title }}</span>
                              <span v-if="app.uri" class="instance-app-uri" :title="app.uri">{{ app.uri }}</span>
                            </div>
                          </template>
                          <span v-else class="agent-muted">—</span>
                        </td>
                        <td class="instance-actions">
                          <div class="instance-action-menu">
                          <template v-if="instance.id">
                            <t-button size="small" variant="text" @click="openLog(agent, instance)">查看日志</t-button>
                            <t-button
                              v-if="!isRunning(instance) && canService(agent, 'start')"
                              size="small"
                              theme="primary"
                              :loading="serviceLoading[serviceKey(agent, instance)] === true"
                              @click="confirmService(agent, instance, 'start')"
                            >
                              启动
                            </t-button>
                            <t-button
                              v-if="isRunning(instance) && canService(agent, 'restart')"
                              size="small"
                              variant="outline"
                              :loading="serviceLoading[serviceKey(agent, instance)] === true"
                              @click="confirmService(agent, instance, 'restart')"
                            >
                              重启
                            </t-button>
                            <t-button
                              v-if="isRunning(instance) && canService(agent, 'stop')"
                              size="small"
                              theme="danger"
                              variant="outline"
                              :loading="serviceLoading[serviceKey(agent, instance)] === true"
                              @click="confirmService(agent, instance, 'stop')"
                            >
                              停止
                            </t-button>
                          </template>
                          <span v-else class="agent-muted">—</span>
                          </div>
                        </td>
                      </tr>
                    </tbody>
                  </table>
                </div>
              </div>

              <aside class="ip-card__agent">
                <dl class="agent-conn-facts">
                  <div class="agent-conn-row">
                    <dt>心跳</dt>
                    <dd :title="agent.lastSeenAt || ''">{{ heartbeatText(agent.lastSeenAt) }}</dd>
                  </div>
                  <div class="agent-conn-row">
                    <dt>BAS_HOME</dt>
                    <dd class="agent-conn-home" :title="agent.basHome || ''">{{ agent.basHome || '-' }}</dd>
                  </div>
                </dl>
                <dl class="agent-conn-metrics">
                  <div class="agent-conn-row">
                    <dt>CPU</dt>
                    <dd>{{ cpuText(agent) }}</dd>
                  </div>
                  <div class="agent-conn-row">
                    <dt>内存</dt>
                    <dd>{{ memoryText(agent) }}</dd>
                  </div>
                  <div class="agent-conn-row">
                    <dt>磁盘</dt>
                    <dd class="agent-conn-disk">
                      <span v-for="disk in diskEntries(agent)" :key="disk.mount">
                        {{ disk.mount }} {{ diskCapacityText(disk) }}
                      </span>
                      <span v-if="diskEntries(agent).length === 0">详情未加载</span>
                    </dd>
                  </div>
                </dl>
                <div class="agent-conn-actions">
                  <t-button v-if="agent.supports?.includes('agent:log')" size="small" variant="outline" @click="openAgentLog(agent)">Agent 日志</t-button>
                  <span class="agent-capture" :title="stateCaptureTitle(agent)">状态抓取 {{ stateCaptureText(agent) }}</span>
                </div>
              </aside>
            </div>
          </article>
        </div>
      </section>
    </div>


    <t-dialog
      v-model:visible="logVisible"
      :header="logHeader()"
      width="900px"
      :footer="false"
      @closed="resetLog"
    >
      <div class="log-toolbar">
        <t-input
          v-model="logInstance"
          placeholder="实例名，如 platform.server1"
          :disabled="logTarget === 'agent' || logFollowing"
        />
        <t-input v-model="logFrom" placeholder="起始行（可选）" :disabled="logFollowing" />
        <t-input v-model="logTo" placeholder="结束行（可选）" :disabled="logFollowing" />
        <t-button theme="primary" :loading="logLoading" :disabled="logFollowing" @click="readLogOnce">
          读取
        </t-button>
        <t-button
          v-if="logTarget === 'instance' && !logFollowing"
          variant="outline"
          :disabled="logLoading"
          @click="startFollowing"
        >
          跟随尾部
        </t-button>
        <t-button
          v-else-if="logTarget === 'instance'"
          theme="danger"
          variant="outline"
          @click="stopFollowing"
        >
          停止跟随
        </t-button>
      </div>
      <t-alert v-if="logError" theme="error" :message="logError" class="agent-alert" />
      <div class="log-status">
        <t-tag v-if="logReconnecting" theme="warning" variant="light">重连中</t-tag>
        <t-tag v-else-if="logFollowing" theme="success" variant="light">跟随中</t-tag>
        <t-tag v-else-if="logLoading" variant="light">连接中</t-tag>
        <span v-if="logLoaded" class="log-meta">
          共 {{ logTotal }} 行 · 当前显示 {{ logLines.length }} 行
        </span>
        <t-button v-if="logLoaded" size="small" variant="text" @click="clearLogView">清空</t-button>
        <t-button
          v-if="logLoaded"
          size="small"
          variant="text"
          title="复制日志"
          :disabled="logLines.length === 0"
          @click="copyLog"
        >
          <template #icon><CopyIcon /></template>
        </t-button>
        <t-button
          v-if="logLoaded"
          size="small"
          variant="text"
          title="下载日志"
          :disabled="logLines.length === 0"
          @click="downloadLog"
        >
          <template #icon><DownloadIcon /></template>
        </t-button>
      </div>
      <pre v-if="logLoaded" ref="logRef" class="agent-log">{{ logLines.join('\n') || '（空）' }}</pre>
    </t-dialog>

    <t-dialog
      v-model:visible="serviceErrorVisible"
      :header="serviceErrorTitle"
      width="900px"
      :footer="false"
    >
      <p v-if="serviceErrorDetail" class="service-error-detail">{{ serviceErrorDetail }}</p>
      <p v-if="serviceErrorTruncated" class="agent-muted">日志与详情已截断，完整内容请打开实例日志。</p>
      <pre v-if="serviceErrorLogTail.length" class="agent-log">{{ serviceErrorLogTail.join('\n') }}</pre>
    </t-dialog>

    <ProxyHealthDialog v-model:visible="proxyHealthVisible" :project="selectedProject" />
  </section>
</template>

<script setup lang="ts">
import { JsonApiRequestError } from '@beangle/ems-app'
import { CheckIcon, ChevronDownIcon, CopyIcon, DownloadIcon, ErrorCircleFilledIcon } from 'tdesign-icons-vue-next'
import { DialogPlugin, MessagePlugin } from 'tdesign-vue-next'
import ProxyHealthDialog from '@/components/ProxyHealthDialog.vue'
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { getMicdnProject, reloadMicdnProject } from '@/api/micdn'
import { applyProjectProxy } from '@/api/project-detail'
import { attributeText, listResource } from '@/api/resource'
import {
  followAgentLog,
  listAgents,
  listAgentSummaries,
  readAgentOwnLog,
  readAgentLog,
  requestAgentReport,
  serviceAgentInstance,
  type AgentDiskInfo,
  type AgentInstance,
  type AgentLinkMutex,
  type AgentLogEvent,
  type AgentLogWindow,
  type AgentOrganization,
  type AgentServiceAction,
  type AgentStatus,
  type AgentSummary,
} from '@/api/agents'

/** 同一个 project 下的多台 agent（每台一张连接卡片，实例表合并）。 */
interface AgentGroup {
  project: string
  org?: AgentOrganization
  agents: AgentStatus[]
}

const agents = ref<AgentStatus[]>([])
const loading = ref(false)
const error = ref('')
const configOpsLoading = ref(false)
const configOpsError = ref('')
const micdnHosts = ref<string[]>([])
const micdnConfigCount = ref(0)
const micdnComponentCount = ref(0)
const proxyHosts = ref<string[]>([])
const proxyEndpoint = ref('')
const proxyEngine = ref('')
const micdnReloading = ref(false)
const proxyApplying = ref(false)
const proxyHealthVisible = ref(false)
let configOpsGeneration = 0
const serviceLoading = ref<Record<string, boolean>>({})
const serviceErrorVisible = ref(false)
const serviceErrorTitle = ref('节点应答失败')
const serviceErrorDetail = ref('')
const serviceErrorLogTail = ref<string[]>([])
const serviceErrorTruncated = ref(false)


const logVisible = ref(false)
const logAgent = ref('')
const logIp = ref('')
const logTarget = ref<'instance' | 'agent'>('instance')
const logInstance = ref('')
const logFrom = ref('')
const logTo = ref('')
const logLoading = ref(false)
const logError = ref('')
const logLoaded = ref(false)
const logFollowing = ref(false)
const logReconnecting = ref(false)
const logLines = ref<string[]>([])
const logTotal = ref(0)
const logRef = ref<HTMLElement>()

const POLL_SECONDS = 30
const secondsLeft = ref(POLL_SECONDS)
const refreshing = ref(false)

let timer: ReturnType<typeof setInterval> | undefined
let logSource: EventSource | undefined
let logGeneration = 0

const LOG_TAIL_LINES = 200
const LOG_MAX_LINES = 2000

const delay = (milliseconds: number) => new Promise((resolve) => setTimeout(resolve, milliseconds))

const logHeader = () => {
  if (!logAgent.value) return '实例日志'
  const who = logIp.value ? `${logAgent.value}@${logIp.value}` : logAgent.value
  if (logTarget.value === 'agent') return `${who} · Agent 日志`
  return logInstance.value ? `${who} · ${logInstance.value} 日志` : `${who} · 实例日志`
}

let loadGeneration = 0
let loadingProject = ''

async function load(quiet = false) {
  const project = selectedProject.value
  // 轮询只在同一个项目上合并；切换项目时必须立即发起新请求。
  if (loading.value && quiet && project === loadingProject) return
  const generation = ++loadGeneration
  loadingProject = project
  loading.value = true
  if (!quiet) error.value = ''
  try {
    // 有选中项目时只取该项目的 agent；没有选中项目时才取全部用于初始选择。
    const result = await listAgents(project || undefined)
    if (generation !== loadGeneration) return
    agents.value = result
  } catch (reason) {
    if (generation === loadGeneration)
      error.value = errorText(reason)
  } finally {
    if (generation === loadGeneration)
      loading.value = false
  }
}

/** 同一 project 的 agent 归到一张卡片：实例表合并，右侧列各台连接信息。 */
const groups = computed<AgentGroup[]>(() => {
  const byProject = new Map<string, AgentGroup>()
  for (const agent of agents.value) {
    let group = byProject.get(agent.project)
    if (!group) {
      group = { project: agent.project, org: agent.org, agents: [] }
      byProject.set(agent.project, group)
    }
    group.org ??= agent.org
    group.agents.push(agent)
  }
  return [...byProject.values()]
})

const MONITOR_PROJECT_KEY = 'bashub.monitor_project'
const route = useRoute()
const router = useRouter()

function readSelectedProject(): string {
  try {
    return window.localStorage.getItem(MONITOR_PROJECT_KEY) ?? ''
  } catch {
    return ''
  }
}

/** 多个 project 同时在线时只展示一个，用右上角下拉切换。 */
const selectedProject = ref(String(route.query.project || readSelectedProject()))

/** 大标题：org.title · project.title。 */
function groupHeading(group: AgentGroup): string {
  const org = groupOrgTitle(group)
  const project = groupSubtitle(group)
  return org === project ? project : `${org} · ${project}`
}

/** 选择框：标题在前，qualifiedName 放在最后。 */
function projectLabel(group: AgentGroup): string {
  return `${groupHeading(group)}  ${groupQualifiedName(group)}`
}

/**
 * 项目切换项来自轻量 summary，而不是从当前项目的 status 里反推；这样只加载一个项目的
 * status 时，右上角仍能切换其他在线项目。
 */
const projectChoices = ref<Array<{ value: string; label: string }>>([])

function summaryLabel(summary: AgentSummary): string {
  const org = summary.org?.title || summary.org?.shortTitle || summary.project
  const title = summary.projectTitle?.trim() || summary.project
  const heading = org === title ? title : `${org} · ${title}`
  return `${heading}  ${summary.qualifiedName || summary.project}`
}

async function loadProjectChoices() {
  try {
    const summaries = await listAgentSummaries()
    const seen = new Set<string>()
    projectChoices.value = summaries
      .filter((summary) => {
        if (!summary.project || seen.has(summary.project)) return false
        seen.add(summary.project)
        return true
      })
      .map((summary) => ({ value: summary.project, label: summaryLabel(summary) }))
  } catch {
    // summary 失败时保留当前项目，页面仍可展示已加载的数据。
  }
}

const projectOptions = computed(() =>
  projectChoices.value.length
    ? projectChoices.value
    : groups.value.map((group) => ({ value: group.project, label: projectLabel(group) })),
)

/** 当前选中的 project；选中的已经离线时退回第一个。 */
const activeGroup = computed<AgentGroup | undefined>(() => {
  const list = groups.value
  if (!list.length) return undefined
  return list.find((group) => group.project === selectedProject.value) ?? list[0]
})

const projectPickerOpen = ref(false)
const projectPickerEl = ref<HTMLElement>()

function chooseProject(value: string) {
  selectedProject.value = value
  projectPickerOpen.value = false
}

function onDocumentClick(event: MouseEvent) {
  if (!projectPickerOpen.value) return
  const target = event.target
  if (target instanceof Node && projectPickerEl.value?.contains(target)) return
  projectPickerOpen.value = false
}

function onDocumentKeydown(event: KeyboardEvent) {
  if (event.key === 'Escape') projectPickerOpen.value = false
}

/** 当前 project 的本地组网拓扑：按 group 汇总 master/follower 和 LinkMutex。 */
const topology = computed(() => {
  const map = new Map<string, { group: string; masters: AgentStatus[]; followers: AgentStatus[]; linkMutex?: AgentLinkMutex; total: number }>()
  for (const agent of activeGroup.value?.agents ?? []) {
    const groupName = agent.group || 'default_group'
    let item = map.get(groupName)
    if (!item) {
      item = { group: groupName, masters: [], followers: [], total: 0 }
      map.set(groupName, item)
    }
    item.total++
    if (agent.role === 'master') item.masters.push(agent)
    else if (agent.role === 'follower') item.followers.push(agent)
    if (agent.linkMutex) item.linkMutex = agent.linkMutex
  }
  // 只有正在使用 LinkMutex 的连接行为才展示拓扑；普通 master/follower 常驻不展示。
  return [...map.values()]
    .filter((item) => item.linkMutex !== undefined)
    .sort((a, b) => a.group.localeCompare(b.group))
})

function agentLabel(agent: AgentStatus): string {
  return agent.host || agent.ip || agent.project
}

/** 卡片模板按数组渲染，但只放当前选中的那个 project。 */
const visibleGroups = computed(() => (activeGroup.value ? [activeGroup.value] : []))

watch(
  groups,
  (list) => {
    if (!list.length) return
    if (!list.some((group) => group.project === selectedProject.value)) {
      selectedProject.value = list[0].project
    }
  },
  { immediate: true },
)

watch(selectedProject, (value, previous) => {
  projectPickerOpen.value = false
  try {
    window.localStorage.setItem(MONITOR_PROJECT_KEY, value)
  } catch {
    /* 隐私模式等场景忽略写入失败 */
  }
  if (value && value !== previous) void load(true)
})

watch(
  () => route.query.project,
  (value) => {
    if (typeof value === 'string' && groups.value.some((group) => group.project === value)) {
      selectedProject.value = value
    }
  },
)

const configProjectId = computed(() => activeGroup.value?.agents[0]?.projectId)

const onlineIps = computed(() => new Set(
  (activeGroup.value?.agents ?? [])
    .flatMap((agent) => [agent.ip, agent.host])
    .filter((host): host is string => Boolean(host)),
))
const micdnAllOnline = computed(() =>
  micdnHosts.value.length > 0 && micdnHosts.value.every((host) => onlineIps.value.has(host)),
)
function micdnAgentFor(host: string) {
  return (activeGroup.value?.agents ?? []).find((agent) => agent.ip === host || agent.host === host)
}
const micdnStates = computed(() => micdnHosts.value.map((host) => micdnAgentFor(host)?.os?.micdn?.state))
const micdnAllRunning = computed(() =>
  micdnStates.value.length > 0 && micdnStates.value.every((state) => state === 'active'),
)
const micdnVersionText = computed(() => {
  const versions = new Set<string>()
  for (const host of micdnHosts.value) {
    const version = micdnAgentFor(host)?.os?.micdn?.version
    if (version) versions.add(version)
  }
  return versions.size > 0 ? [...versions].join(' / ') : '版本未上报'
})
const micdnStatusLabel = computed(() => {
  if (micdnHosts.value.length === 0) return '未登记'
  if (!micdnAllOnline.value) return '节点离线'
  if (micdnAllRunning.value) return '在线'
  if (micdnStates.value.some((state) => !state)) return '状态未知'
  if (micdnStates.value.some((state) => state === 'active')) return '部分停止'
  return '已停止'
})
const proxyAllOnline = computed(() =>
  proxyHosts.value.length > 0 && proxyHosts.value.every((host) => onlineIps.value.has(host)),
)
function proxyAgentFor(host: string) {
  return (activeGroup.value?.agents ?? []).find((agent) => agent.ip === host || agent.host === host)
}
const proxyStates = computed(() => proxyHosts.value.map((host) =>
  proxyAgentFor(host)?.os?.proxyState?.haproxy,
))
const proxyAllRunning = computed(() =>
  proxyStates.value.length > 0 && proxyStates.value.every((state) => state?.active === true),
)
const proxyStatusLabel = computed(() => {
  if (proxyHosts.value.length === 0) return '未登记'
  if (!proxyAllOnline.value) return '节点离线'
  if (proxyAllRunning.value) return '在线'
  if (proxyStates.value.some((state) => !state)) return '状态未知'
  if (proxyStates.value.some((state) => state?.active === true)) return '部分停止'
  return '已停止'
})
const proxyEngineLabel = computed(() => {
  if (proxyEngine.value === 'haproxy') return 'HAProxy'
  if (proxyEngine.value) return `${proxyEngine.value}（不支持）`
  return '未配置'
})
const proxyVersionText = computed(() => {
  if (!proxyEngineValid.value) return ''
  const versions = new Set<string>()
  const targets = new Set(proxyHosts.value)
  for (const agent of activeGroup.value?.agents ?? []) {
    if (!targets.has(agent.ip ?? '') && !targets.has(agent.host ?? '')) continue
    const version = agent.os?.proxy?.haproxy
    if (version) versions.add(version)
  }
  return versions.size > 0 ? [...versions].join(' / ') : '版本未上报'
})
const proxyEngineValid = computed(() => proxyEngine.value === 'haproxy')
const proxyBackendStats = computed(() => {
  const servers = proxyHosts.value.flatMap((host) => proxyAgentFor(host)?.proxy?.servers ?? [])
  return {
    total: servers.length,
    down: servers.filter((server) => server.status && server.status !== 'UP').length,
    available: proxyHosts.value.some((host) => proxyAgentFor(host)?.proxy?.available === true),
    hasState: proxyHosts.value.some((host) => proxyAgentFor(host)?.proxy !== undefined),
  }
})
const proxyBackendSummary = computed(() => {
  const { total, down } = proxyBackendStats.value
  if (total === 0) return ''
  return `${total - down}/${total} 后端 UP`
})
const proxyBackendWarning = computed(() => {
  const { total, down, available, hasState } = proxyBackendStats.value
  if (!hasState) return ''
  if (!available) return '后端状态不可用'
  if (total === 0 || down === 0) return ''
  if (down === total) return '后端全部异常'
  return `${down} 个后端异常`
})

function hostList(value: unknown): string[] {
  const text = Array.isArray(value) ? value.join(',') : String(value ?? '')
  return [...new Set(text.split(',').map((host) => host.trim()).filter(Boolean))]
}

/** 读取当前 Project 的 micdn 节点和代理 endpoint；与详情页使用同一套数据。 */
async function loadConfigOps(projectId?: string) {
  const generation = ++configOpsGeneration
  configOpsLoading.value = true
  configOpsError.value = ''
  micdnHosts.value = []
  micdnConfigCount.value = 0
  proxyHosts.value = []
  proxyEndpoint.value = ''
  proxyEngine.value = ''
  micdnComponentCount.value = 0
  if (!projectId) {
    configOpsLoading.value = false
    configOpsError.value = '节点尚未上报 Project ID，无法读取配置节点'
    return
  }

  const [micdnResult, endpointResult] = await Promise.allSettled([
    getMicdnProject(projectId),
    listResource('/endpoints', {
      filters: { 'endpoint.project.id': projectId },
      pageSize: 100,
    }),
  ])
  if (generation !== configOpsGeneration) return

  const errors: string[] = []
  if (micdnResult.status === 'fulfilled') {
    const configs = micdnResult.value.configs ?? []
    micdnConfigCount.value = configs.length
    micdnHosts.value = [...new Set(configs.flatMap((entry) => entry.hosts).map((host) => host.trim()).filter(Boolean))]
    micdnComponentCount.value = new Set(
      configs.flatMap((entry) => entry.bindings.map((binding) => binding.componentId)),
    ).size
  } else {
    errors.push('Micdn 配置加载失败')
  }

  if (endpointResult.status === 'fulfilled') {
    const rows = endpointResult.value.rows
    const endpoint = rows.find((row) => attributeText(row.attributes.name) === 'default') ?? rows[0]
    if (endpoint) {
      proxyEndpoint.value = attributeText(endpoint.attributes.name)
      proxyEngine.value = attributeText(endpoint.attributes.engine)
      proxyHosts.value = hostList(endpoint.attributes.ips)
    }
  } else {
    errors.push('代理 endpoint 加载失败')
  }
  configOpsError.value = errors.join('；')
  configOpsLoading.value = false
}

watch(() => configProjectId.value, (projectId) => {
  void loadConfigOps(projectId)
}, { immediate: true })

function operationFailureText(item: { host: string; error?: string; data?: unknown }): string {
  let detail = item.error || '未知错误'
  if (item.data && typeof item.data === 'object' && 'detail' in item.data) {
    const value = (item.data as { detail?: unknown }).detail
    if (typeof value === 'string' && value.length > 0)
      detail += `\n${value}`
  }
  return `${item.host}\n${detail}`
}

function showOperationError(title: string, detail: string) {
  serviceErrorTitle.value = title
  serviceErrorDetail.value = detail
  serviceErrorLogTail.value = []
  serviceErrorTruncated.value = false
  serviceErrorVisible.value = true
}

function confirmReloadMicdn() {
  if (!configProjectId.value || !micdnAllOnline.value) return
  const dialog = DialogPlugin.confirm({
    header: 'Reload Micdn',
    body: `将向 ${micdnHosts.value.join(', ')} 重新下发 micdn.xml 并重启 Micdn，确定继续？`,
    onConfirm: () => {
      dialog.destroy()
      void reloadMicdnFromMonitor()
    },
  })
}

async function reloadMicdnFromMonitor() {
  if (!configProjectId.value || !micdnAllOnline.value) return
  micdnReloading.value = true
  try {
    const results = await reloadMicdnProject(configProjectId.value)
    const failed = results.filter((item) => !item.ok)
    if (failed.length > 0) {
      showOperationError('Micdn reload 失败', failed.map(operationFailureText).join('\n\n'))
    } else {
      MessagePlugin.success('micdn 已 reload')
    }
  } catch (reason) {
    showOperationError('Micdn reload 失败', errorText(reason))
  } finally {
    micdnReloading.value = false
  }
}

function confirmApplyProxy() {
  if (!configProjectId.value || !proxyAllOnline.value || !proxyEngineValid.value) return
  const dialog = DialogPlugin.confirm({
    header: '应用代理配置',
    body: `将在 ${proxyHosts.value.join(', ')} 上应用 ${proxyEngine.value} 配置并 reload。`,
    onConfirm: () => {
      dialog.destroy()
      void applyProxyFromMonitor()
    },
  })
}

async function applyProxyFromMonitor() {
  if (!configProjectId.value || !proxyAllOnline.value || !proxyEngineValid.value) return
  proxyApplying.value = true
  try {
    const results = await applyProjectProxy(
      configProjectId.value,
      proxyEngine.value,
      proxyEndpoint.value,
    )
    const failed = results.filter((item) => !item.ok)
    if (failed.length > 0) {
      showOperationError('代理应用失败', failed.map(operationFailureText).join('\n\n'))
    } else {
      MessagePlugin.success('代理配置已应用')
    }
  } catch (reason) {
    showOperationError('代理应用失败', errorText(reason))
  } finally {
    proxyApplying.value = false
  }
}

/** 运行历史是独立页面：`/monitor/agents/:project/history`。 */
function goHistory(project: string) {
  if (!project) return
  void router.push(`/monitor/agents/${encodeURIComponent(project)}/history`)
}

function goEvents(project: string) {
  if (!project) return
  void router.push(`/monitor/agents/${encodeURIComponent(project)}/events`)
}

/** 跳到该 project 的配置详情（管理 server.xml / webapp 的地方）。 */
function goProject(projectId?: string) {
  if (!projectId) return
  void router.push(`/config/projects/${encodeURIComponent(projectId)}`)
}

/** 同一 project 下多台 agent 的键：后端用 `ip` 区分机器，没有 ip 时退回 host。 */
function agentKey(agent: AgentStatus): string {
  return `${agent.project}@${agent.ip || agent.host || ''}`
}

/** 实例详情页：project + server + agent ip。 */
function serverDetailPath(agent: AgentStatus, instance: AgentInstance): string {
  return `/monitor/agents/${encodeURIComponent(agent.project)}/servers/${encodeURIComponent(instance.id || '')}?ip=${encodeURIComponent(agent.ip || '')}`
}

/** 运行/停止数以实例表为准：service:start 后 agent 先补发 report:bas，health 要等下一次采样。 */
function runningOf(agent: AgentStatus): number {
  return instancesOf(agent).filter(isRunning).length
}

function stoppedOf(agent: AgentStatus): number {
  return instancesOf(agent).filter((instance) => !isRunning(instance)).length
}

function agentGroupRunning(group: AgentGroup): number {
  return group.agents.reduce((sum, agent) => sum + runningOf(agent), 0)
}

function agentGroupStopped(group: AgentGroup): number {
  return group.agents.reduce((sum, agent) => sum + stoppedOf(agent), 0)
}

/** 单台 agent 的实例：运行中的在前，失败/停止的在后，两组内按 server 名升序。 */
function agentInstances(agent: AgentStatus): AgentInstance[] {
  return instancesOf(agent).sort((a, b) => {
    const rank = Number(!isRunning(a)) - Number(!isRunning(b))
    return rank || (a.id || '').localeCompare(b.id || '', 'zh-CN', { numeric: true })
  })
}

/**
 * 手动刷新：让当前 project 的每台 agent 重报一次，再取一次完整快照，倒计时归零重来。
 * 30 秒自动刷新只重读 `/agents/status`，不打扰 agent。
 */
async function refreshNow() {
  if (refreshing.value) return
  refreshing.value = true
  secondsLeft.value = POLL_SECONDS
  try {
    const group = activeGroup.value
    if (group) {
      const results = await Promise.allSettled(
        group.agents.map((agent) => requestAgentReport(agent.project, agent.ip)),
      )
      const rejected = results.filter(
        (result): result is PromiseRejectedResult => result.status === 'rejected',
      )
      if (rejected.length === results.length && rejected.length > 0) {
        MessagePlugin.error(errorText(rejected[0].reason))
      }
      await delay(900)
    }
    await load()
  } finally {
    refreshing.value = false
  }
}

/** 加载失败的 Logo 按 project 记住，避免每次重渲染都再请求一次坏地址。 */
const failedLogos = ref<Record<string, boolean>>({})

/** 机构标题；没有机构信息时退回 project。 */
function groupOrgTitle(group: AgentGroup): string {
  return group.org?.title || group.org?.shortTitle || group.project
}

/** project 的说明；没有时退回 project 名称。 */
function groupSubtitle(group: AgentGroup): string {
  return group.agents[0]?.projectTitle?.trim() || group.project
}

/** 后端约定的 org.name.project.name；SPA 不自行拼接。 */
function groupQualifiedName(group: AgentGroup): string {
  return group.agents[0]?.qualifiedName?.trim() || ''
}

function groupLogo(group: AgentGroup): string {
  const url = group.org?.logoUrl
  return url && !failedLogos.value[group.project] ? url : ''
}



/** Logo 加载失败只隐藏图片，标题与在线状态照常显示。 */
function markLogoFailed(project: string) {
  failedLogos.value = { ...failedLogos.value, [project]: true }
}

function canService(agent: AgentStatus, action: AgentServiceAction): boolean {
  return agent.supports?.includes(`service:${action}`) === true
}

function serviceKey(agent: AgentStatus, instance: AgentInstance): string {
  return `${agentKey(agent)}:${instance.id ?? instance.pid ?? ''}`
}

function confirmService(agent: AgentStatus, instance: AgentInstance, action: AgentServiceAction) {
  const name = instance.id || '该实例'
  const label = action === 'restart' ? '重启' : action === 'stop' ? '停止' : '启动'
  const dialog = DialogPlugin.confirm({
    header: `${label}实例`,
    body: action === 'stop'
      ? `确定停止 ${name}？停止后该实例的对外服务会立即中断。`
      : action === 'start'
        ? `确定启动 ${name}？`
        : `确定${label} ${name}？实例会短暂中断。`,
    onConfirm: () => {
      // 启停要等 agent 回执（后端最多等 120 秒），确认框先关，进度交给
      // 实例按钮的 loading 与结果消息，避免用户以为点击没生效而重复点击。
      dialog.destroy()
      void runService(agent, instance, action)
    },
  })
}

async function runService(agent: AgentStatus, instance: AgentInstance, action: AgentServiceAction) {
  if (!instance.id) return
  const key = serviceKey(agent, instance)
  // 同一实例已有启停请求在途时不再下发，挡住确认框淡出期间的二次点击。
  if (serviceLoading.value[key]) return
  serviceLoading.value = { ...serviceLoading.value, [key]: true }
  try {
    const result = await serviceAgentInstance(agent.project, instance.id, action, agent.ip)
    const label = action === 'restart' ? '重启' : action === 'stop' ? '停止' : '启动'
    MessagePlugin.success(`${instance.id} 已${label}（${result.state}）`)
    await waitForServiceSnapshot(agent, instance.id, result.state)
  } catch (reason) {
    const failure = serviceFailure(reason)
    if (failure) {
      serviceErrorTitle.value = failure.title
      serviceErrorDetail.value = failure.detail
      serviceErrorLogTail.value = failure.logTail
      serviceErrorTruncated.value = failure.truncated
      serviceErrorVisible.value = true
    } else {
      MessagePlugin.error(errorText(reason))
    }
  } finally {
    serviceLoading.value = { ...serviceLoading.value, [key]: false }
  }
}

/**
 * 启停接口只等到 agent 执行完，agent 随后补发的 `report:bas` 可能晚于 HTTP 响应；
 * 直接取快照常常还是旧状态。短轮询几次，等列表真的反映新状态再收工；
 * 都等不到（agent 慢或报告丢了）就交给 30 秒轮询兜底。
 */
async function waitForServiceSnapshot(
  agent: AgentStatus,
  instance: string,
  expected: 'running' | 'stopped',
) {
  for (const wait of [800, 1200, 1500]) {
    await delay(wait)
    await load(true)
    const current = agents.value.find((item) => agentKey(item) === agentKey(agent))
    const running = (current?.basReport?.instances ?? []).some((item) => item.id === instance)
    if ((expected === 'running') === running) return
  }
}

function openLog(agent: AgentStatus, instance: AgentInstance) {
  logTarget.value = 'instance'
  logAgent.value = agent.project
  logIp.value = agent.ip || ''
  logInstance.value = instance.id || ''
  logFrom.value = ''
  logTo.value = ''
  logError.value = ''
  resetLogWindow()
  logVisible.value = true
  if (logInstance.value) void startFollowing()
}

function openAgentLog(agent: AgentStatus) {
  logTarget.value = 'agent'
  logAgent.value = agent.project
  logIp.value = agent.ip || ''
  logInstance.value = ''
  logFrom.value = ''
  logTo.value = ''
  logError.value = ''
  resetLogWindow()
  logVisible.value = true
  void readLogOnce()
}

async function readLogOnce() {
  if (logLoading.value) return
  stopFollowing()
  if (logTarget.value === 'instance' && !logInstance.value.trim()) {
    logError.value = '请填写实例名'
    return
  }
  logLoading.value = true
  logError.value = ''
  resetLogWindow()
  try {
    const hasRange = logFrom.value.trim() || logTo.value.trim()
    const window = logTarget.value === 'agent'
      ? await readAgentOwnLog(
          logAgent.value,
          logFrom.value,
          logTo.value,
          hasRange ? undefined : LOG_TAIL_LINES,
          logIp.value || undefined,
        )
      : await readAgentLog(
          logAgent.value,
          logInstance.value.trim(),
          logFrom.value,
          logTo.value,
          hasRange ? undefined : LOG_TAIL_LINES,
          logIp.value || undefined,
        )
    applyWindow(window)
  } catch (reason) {
    logError.value = errorText(reason)
  } finally {
    logLoading.value = false
  }
}

/** 打开 SSE：首次取尾部，之后服务端推送增量；断线由 EventSource 自动重连。 */
function startFollowing() {
  if (logLoading.value) return
  if (logTarget.value !== 'instance') return
  stopFollowing()
  const generation = logGeneration
  if (!logInstance.value.trim()) {
    logError.value = '请填写实例名'
    return
  }
  logLoading.value = true
  logError.value = ''
  resetLogWindow()
  const source = followAgentLog(logAgent.value, logInstance.value.trim(), LOG_TAIL_LINES,
    logIp.value || undefined)
  logSource = source

  source.onopen = () => {
    if (generation !== logGeneration) {
      source.close()
      return
    }
    logLoading.value = false
    logFollowing.value = true
    logReconnecting.value = false
    logError.value = ''
  }

  source.addEventListener('lines', (event) => {
    if (generation !== logGeneration) return
    const window = parseLogEvent(event)
    if (!window) {
      source.close()
      logSource = undefined
      logFollowing.value = false
      logLoading.value = false
      logError.value = '日志数据异常，请重新打开'
      return
    }
    const stickToBottom = nearBottom()
    applyWindow(window, window.reset === true, stickToBottom)
    logFollowing.value = true
    logReconnecting.value = false
    logLoading.value = false
    logError.value = ''
  })

  source.addEventListener('failure', (event) => {
    if (generation !== logGeneration) return
    source.close()
    if (logSource === source) logSource = undefined
    logFollowing.value = false
    logReconnecting.value = false
    logLoading.value = false
    logError.value = failureText(event)
  })

  source.onerror = () => {
    if (generation !== logGeneration) return
    logLoading.value = false
    logReconnecting.value = true
    logError.value = '日志连接中断，正在自动重连…'
  }
}

function applyWindow(window: AgentLogWindow, reset = false, stickToBottom = true) {
  if (reset || logLines.value.length === 0) {
    logLines.value = window.lines.slice(-LOG_MAX_LINES)
  } else {
    logLines.value.push(...window.lines)
    if (logLines.value.length > LOG_MAX_LINES) {
      logLines.value.splice(0, logLines.value.length - LOG_MAX_LINES)
    }
  }
  logTotal.value = window.total
  logLoaded.value = true
  if (stickToBottom) scrollToBottom()
}

function stopFollowing() {
  logGeneration++
  if (logSource) {
    logSource.close()
    logSource = undefined
  }
  logFollowing.value = false
  logReconnecting.value = false
  logLoading.value = false
}

function resetLogWindow() {
  logLines.value = []
  logTotal.value = 0
  logLoaded.value = false
}

function parseLogEvent(event: Event): AgentLogEvent | null {
  try {
    const value = JSON.parse((event as MessageEvent<string>).data) as AgentLogEvent
    return Array.isArray(value.lines) ? value : null
  } catch {
    return null
  }
}

function failureText(event: Event): string {
  try {
    const value = JSON.parse((event as MessageEvent<string>).data) as { error?: string }
    if (value.error) return value.error
    return '日志连接已中断，请重新打开'
  } catch {
    return '日志连接已中断，请重新打开'
  }
}

function clearLogView() {
  logLines.value = []
  logLoaded.value = false
}

/** 复制当前窗口内的日志（不含行号，可直接贴到工单/聊天里）。 */
async function copyLog() {
  const text = logLines.value.join('\n')
  if (!text) return
  try {
    await navigator.clipboard.writeText(text)
    MessagePlugin.success(`已复制 ${logLines.value.length} 行日志`)
  } catch (error) {
    MessagePlugin.error(errorText(error) || '复制失败，请检查浏览器剪贴板权限')
  }
}

/** 下载当前窗口内的日志；文件名带 project、实例与本地时间，便于区分多次抓取。 */
function downloadLog() {
  const text = logLines.value.join('\n')
  if (!text) return
  const url = URL.createObjectURL(new Blob([text], { type: 'text/plain;charset=utf-8' }))
  const link = document.createElement('a')
  link.href = url
  link.download = logFileName()
  document.body.appendChild(link)
  link.click()
  link.remove()
  // 立即 revoke 在部分浏览器会取消下载，延后一拍再释放。
  setTimeout(() => URL.revokeObjectURL(url), 1000)
  MessagePlugin.success('日志已下载')
}

function logFileName(): string {
  const now = new Date()
  const pad = (value: number) => String(value).padStart(2, '0')
  const stamp = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}`
    + `-${pad(now.getHours())}${pad(now.getMinutes())}${pad(now.getSeconds())}`
  const target = logTarget.value === 'agent' ? 'agent' : logInstance.value || 'instance'
  return `${logAgent.value || 'basctl'}-${target}-${stamp}.log`
}

function nearBottom(): boolean {
  const element = logRef.value
  if (!element) return true
  return element.scrollHeight - element.scrollTop - element.clientHeight < 40
}

function scrollToBottom() {
  void nextTick(() => {
    const element = logRef.value
    if (element) element.scrollTop = element.scrollHeight
  })
}

function resetLog() {
  stopFollowing()
  logTarget.value = 'instance'
  logAgent.value = ''
  logInstance.value = ''
  logFrom.value = ''
  logTo.value = ''
  logError.value = ''
  resetLogWindow()
}

function deployStateText(instance: AgentInstance): string {
  switch (instance.deployment?.state) {
    case 'restart': return '待重启'
    case 'undelivered': return '配置未下发'
    case 'unknown': return '配置未知'
    default: return ''
  }
}

function deployStateTheme(instance: AgentInstance): 'warning' | 'default' {
  return instance.deployment?.state === 'restart' ? 'warning' : 'default'
}

function instancesOf(agent: AgentStatus): AgentInstance[] {
  const report = agent.basReport
  const running = report?.instances ?? []
  const healthById = new Map((agent.health ?? []).map((item) => [item.id, item]))
  // 当前 server.xml 已经声明过（含空数组）时，只展示声明项；配置里删掉的
  // server 即使进程还在，也不再作为监控行展示。
  const declaredKnown = Array.isArray(report?.declared)
  if (!declaredKnown) {
    if (running.length === 0) {
      return (agent.health ?? []).map((item) => ({
        id: item.id,
        state: item.state,
        rssBytes: item.rssBytes,
      }))
    }
    return running
      .map((instance) => ({
        ...instance,
        state: 'running' as const,
        rssBytes: instance.rssBytes ?? (instance.id ? healthById.get(instance.id)?.rssBytes : undefined),
      }))
      .sort(compareInstances)
  }
  const declared = report?.declared ?? []
  const runningById = new Map<string, AgentInstance>()
  for (const instance of running) {
    if (instance.id) runningById.set(instance.id, instance)
  }

  const merged: AgentInstance[] = []
  for (const instance of declared) {
    const live = instance.id ? runningById.get(instance.id) : undefined
    if (live) {
      merged.push({
        ...live,
        state: 'running',
        rssBytes: live.rssBytes ?? healthById.get(live.id || '')?.rssBytes,
      })
      if (instance.id) runningById.delete(instance.id)
    } else {
      merged.push({ ...instance, state: 'stopped' })
    }
  }
  return merged.sort(compareInstances)
}

function compareInstances(left: AgentInstance, right: AgentInstance): number {
  return (
    (left.id || '').localeCompare(right.id || '', 'zh-CN', { numeric: true, sensitivity: 'base' }) ||
    (left.pid ?? 0) - (right.pid ?? 0)
  )
}

function isRunning(instance: AgentInstance): boolean {
  return instance.state !== 'stopped' && instance.state !== 'error'
}

/** 实例进程 RSS；只对运行中的实例展示。 */
function instanceMemory(instance: AgentInstance): string {
  if (!isRunning(instance) || typeof instance.rssBytes !== 'number') return '—'
  return formatBytes(instance.rssBytes)
}

function instanceStateLabel(instance: AgentInstance): string {
  if (instance.state === 'error') return '异常'
  return isRunning(instance) ? '运行中' : '已停止'
}

function instanceStatusKind(instance: AgentInstance): 'running' | 'stopped' | 'error' {
  if (instance.state === 'error') return 'error'
  return isRunning(instance) ? 'running' : 'stopped'
}

/** 卡片副标题：操作系统名称与内核版本；还没上报时给一句提示。 */
function osText(agent: AgentStatus): string {
  const os = agent.os?.os
  if (!os) return '系统信息未上报'
  return [os.name, os.kernel].filter(Boolean).join(' · ') || '系统信息未上报'
}

/** 实例状态来自 health；服务动作后的即时快照来自 bas，二者按最新来源显示。 */
function stateCaptureTime(agent: AgentStatus): string {
  return agent.healthAt || agent.basAt || ''
}

function stateCaptureText(agent: AgentStatus): string {
  const value = stateCaptureTime(agent)
  return value ? heartbeatText(value) : '暂无上报'
}

function stateCaptureTitle(agent: AgentStatus): string {
  const value = stateCaptureTime(agent)
  if (!value) return '还没有收到 health 或 bas 状态上报'
  const source = agent.healthAt ? 'health' : 'bas'
  return `${source} · ${value}`
}

/** 心跳时间：近期显示相对时间，较早时退回绝对时间。 */
function heartbeatText(value?: string): string {
  if (!value) return '-'
  const at = new Date(value).getTime()
  if (Number.isNaN(at)) return value
  const seconds = Math.max(0, Math.floor((Date.now() - at) / 1000))
  if (seconds < 60) return `${seconds} 秒前`
  if (seconds < 3600) return `${Math.floor(seconds / 60)} 分钟前`
  return shortTime(value)
}

/** 时间只留「月日T时分秒」；时区由服务器 locale 决定，卡面上不重复展示。 */
function shortTime(value?: string): string {
  if (!value) return '-'
  const match = /^\d{4}-(\d{2}-\d{2})T(\d{2}:\d{2}:\d{2})/.exec(value)
  return match ? `${match[1]}T${match[2]}` : value
}

function cpuText(agent: AgentStatus): string {
  const cpu = agent.os?.cpu
  if (!cpu) return '详情未加载'
  const loads = [cpu.load1, cpu.load5, cpu.load15]
    .filter((value): value is number => typeof value === 'number')
    .join(' / ')
  const cores = typeof cpu.cores === 'number' ? `${cpu.cores} 核` : '核数不可用'
  return loads ? `${cores} · load ${loads}` : cores
}

function memoryText(agent: AgentStatus): string {
  const mem = agent.os?.mem
  if (!mem || typeof mem.total !== 'number') return '详情未加载'
  if (typeof mem.available !== 'number') return formatBytes(mem.total)
  const used = mem.total - mem.available
  return `${formatBytes(used)} / ${formatBytes(mem.total)}`
}

/** 磁盘按同一单位显示「已用/总量」，单位只写在末尾。 */
function diskCapacityText(disk: AgentDiskInfo): string {
  if (typeof disk.total !== 'number' || disk.total <= 0) return '—'
  const useGigabytes = disk.total >= 1024 ** 3
  const divisor = useGigabytes ? 1024 ** 3 : 1024 ** 2
  const unit = useGigabytes ? 'GB' : 'MB'
  const available = typeof disk.available === 'number' ? disk.available : disk.total
  const used = Math.max(0, disk.total - available)
  const format = (value: number) => {
    const amount = value / divisor
    return amount >= 10 ? amount.toFixed(0) : amount.toFixed(1)
  }
  return `${format(used)}/${format(disk.total)} ${unit}`
}

function isIgnoredDiskMount(mount?: string): boolean {
  return mount === '/boot' || !!mount?.startsWith('/boot/')
    || mount === '/snap' || !!mount?.startsWith('/snap/')
    || !!mount?.startsWith('/var/lib/snapd/snap/')
}

function diskEntries(agent: AgentStatus): AgentDiskInfo[] {
  return (agent.os?.disk ?? [])
    .filter((disk) => !isIgnoredDiskMount(disk.mount))
    .sort((a, b) => (a.mount === '/' ? -1 : b.mount === '/' ? 1 : (a.mount || '').localeCompare(b.mount || '')))
}

function formatBytes(value: number): string {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB']
  let amount = value
  let unit = 0
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024
    unit++
  }
  return `${amount >= 10 || unit === 0 ? amount.toFixed(0) : amount.toFixed(1)} ${units[unit]}`
}

function errorText(reason: unknown): string {
  return reason instanceof Error ? reason.message : String(reason)
}

interface ServiceFailure {
  title: string
  detail: string
  logTail: string[]
  truncated: boolean
}

function serviceFailure(reason: unknown): ServiceFailure | null {
  if (!(reason instanceof JsonApiRequestError)) return null
  const error = (reason.errors[0] ?? {}) as {
    title?: string
    detail?: string
    meta?: { detail?: unknown; logTail?: unknown; truncated?: unknown }
  }
  const meta = error.meta
  if (!meta) return null
  const detail = typeof meta.detail === 'string' ? meta.detail : ''
  const logTail = Array.isArray(meta.logTail)
    ? meta.logTail.filter((line): line is string => typeof line === 'string')
    : []
  if (!detail && logTail.length === 0) return null
  return {
    title: error.title || '节点应答失败',
    detail: detail || error.detail || reason.message,
    logTail,
    truncated: meta.truncated === true,
  }
}

onMounted(() => {
  document.addEventListener('click', onDocumentClick)
  document.addEventListener('keydown', onDocumentKeydown)
  void loadProjectChoices()
  void load()
  timer = setInterval(() => {
    secondsLeft.value -= 1
    if (secondsLeft.value > 0) return
    secondsLeft.value = POLL_SECONDS
    void load(true)
  }, 1000)
})

onBeforeUnmount(() => {
  document.removeEventListener('click', onDocumentClick)
  document.removeEventListener('keydown', onDocumentKeydown)
  if (timer) clearInterval(timer)
  stopFollowing()
})
</script>

<style scoped>
.agent-alert {
  margin-bottom: 16px;
}

.agent-empty {
  padding: 48px 16px;
  border: 1px dashed var(--td-component-stroke);
  border-radius: 6px;
  color: var(--td-text-color-secondary);
}

.agent-grid {
  display: flex;
  flex-direction: column;
  gap: 20px;
  padding: 0 12px 16px;
}

/* project 不再套卡片：标题直接落在页面上，IP 卡片占满整宽。 */
.agent-group {
  display: flex;
  flex-direction: column;
  gap: 10px;
}

.agent-card-head,
.agent-title-row,
.agent-name,
.log-toolbar {
  display: flex;
  align-items: center;
  gap: 8px;
}

.agent-card-head {
  align-items: flex-start;
}

.agent-title-row {
  justify-content: space-between;
}

.agent-identity {
  flex: 1;
  min-width: 0;
}

.agent-card-head h3,
/* 机构 Logo：固定方形，长宽比不一致时留白而不是拉伸。 */
.agent-org-logo {
  flex: 0 0 auto;
  width: 32px;
  height: 32px;
  border-radius: 4px;
  object-fit: contain;
}

/* 项目标题处的 project 切换：原生 div/button 下拉，不用 t-select。 */
.project-picker {
  position: relative;
  min-width: 0;
  max-width: 100%;
}

.project-picker__trigger {
  display: flex;
  align-items: center;
  gap: 8px;
  max-width: min(520px, calc(100vw - 48px));
  padding: 4px 8px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
  color: var(--td-text-color-primary);
  font-size: 17px;
  font-weight: 600;
  line-height: 1.3;
  text-align: left;
  cursor: pointer;
}

.project-picker__trigger:hover {
  border-color: var(--td-brand-color);
}

.project-picker__label {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.project-picker__chevron {
  flex: none;
  font-size: 16px;
  transition: transform 0.15s ease;
}

.project-picker__chevron.is-open {
  transform: rotate(180deg);
}

.project-picker__menu {
  position: absolute;
  top: calc(100% + 4px);
  left: 0;
  z-index: 30;
  min-width: min(360px, calc(100vw - 48px));
  max-width: min(560px, calc(100vw - 48px));
  max-height: 320px;
  overflow: auto;
  padding: 4px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
  box-shadow: 0 8px 24px rgb(0 0 0 / 14%);
}

.project-picker__option {
  display: flex;
  width: 100%;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 8px 9px;
  border: 0;
  border-radius: 4px;
  background: transparent;
  color: var(--td-text-color-primary);
  font-size: 13px;
  text-align: left;
  cursor: pointer;
}

.project-picker__option:hover {
  background: var(--td-bg-color-container-hover);
}

.project-picker__option.is-selected {
  color: var(--td-brand-color);
  background: var(--td-brand-color-light);
}

.project-picker__check {
  flex: none;
  font-size: 15px;
}

.topology-compact {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 14px;
  margin-bottom: 10px;
  padding: 6px 10px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  color: var(--td-text-color-secondary);
  font-size: 12px;
  background: var(--td-bg-color-container);
}

.topology-compact__title {
  color: var(--td-text-color-placeholder);
  font-weight: 600;
}

.topology-compact__row {
  display: flex;
  align-items: center;
  gap: 8px;
}

.topology-compact__group {
  font-weight: 600;
}

.topology-compact__ttl {
  color: var(--td-text-color-placeholder);
}

.topology-card {
  margin-bottom: 16px;
  padding: 16px 20px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 8px;
  background: var(--td-bg-color-container);
}

.topology-card__head h3 {
  margin: 0;
  font-size: 16px;
}

.topology-card__head p {
  margin: 4px 0 0;
  color: var(--td-text-color-placeholder);
  font-size: 13px;
}

.topology-list {
  margin-top: 14px;
  display: flex;
  flex-direction: column;
  gap: 10px;
}

.topology-group {
  display: flex;
  gap: 14px;
  align-items: flex-start;
  padding-top: 10px;
  border-top: 1px dashed var(--td-component-stroke);
}

.topology-group__name {
  min-width: 90px;
  font-weight: 600;
}

.topology-group__flow {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 10px;
}

.topology-masters,
.topology-followers {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
}

.topology-link-mutex {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
  padding: 3px 8px;
  border: 1px solid var(--td-warning-color);
  border-radius: 4px;
  color: var(--td-warning-color);
  font-size: 12px;
  background: var(--td-warning-color-light);
}

.topology-expire {
  color: var(--td-text-color-placeholder);
}

.topology-role {
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

.topology-arrow {
  color: var(--td-text-color-placeholder);
}

.topology-empty {
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

.agent-project {
  margin: 2px 0 0;
  color: var(--td-text-color-placeholder);
  font-size: 13px;
}

.agent-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}

.server-card {
  box-sizing: border-box;
  width: 100%;
  padding: 10px 12px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 8px;
  background: var(--td-bg-color-container-hover);
}

.server-card-title {
  margin-bottom: 6px;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
  font-weight: 600;
}

.server-card-facts {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 6px 14px;
}

.server-fact {
  min-width: 0;
}

.server-fact-wide {
  grid-column: 1 / -1;
}

.server-fact > span {
  display: block;
  color: var(--td-text-color-placeholder);
  font-size: 11px;
}

.server-fact > strong {
  display: block;
  overflow: hidden;
  font-size: 12px;
  font-weight: 500;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.server-metrics {
  display: flex;
  flex-wrap: wrap;
  gap: 4px 14px;
  margin-top: 8px;
  padding-top: 8px;
  border-top: 1px solid var(--td-component-stroke);
  color: var(--td-text-color-secondary);
  font-size: 12px;
}

.agent-muted {
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

/* 每台 agent（IP）一张卡片：左侧该机器的 server 表，右侧连接信息。 */
.ip-cards {
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.ip-card {
  overflow: hidden;
  border: 1px solid var(--td-component-stroke);
  border-radius: 8px;
  background: var(--td-bg-color-container);
}

.ip-card__head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 10px 14px;
  border-bottom: 1px solid var(--td-component-stroke);
  background: var(--td-bg-color-container-hover);
}

.ip-card__title {
  display: flex;
  flex: 1;
  align-items: center;
  min-width: 0;
  gap: 8px;
}

.ip-card__ip {
  font-size: 15px;
  font-weight: 600;
  font-variant-numeric: tabular-nums;
}

.ip-card__host {
  overflow: hidden;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.ip-card__os {
  min-width: 0;
  overflow: hidden;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.ip-card__count {
  flex: none;
  color: var(--td-text-color-secondary);
  font-size: 12px;
  font-variant-numeric: tabular-nums;
}

.ip-card__body {
  display: grid;
  grid-template-columns: minmax(0, 1fr) 280px;
  align-items: start;
}

.ip-card__servers {
  min-width: 0;
}

.ip-card__servers .instance-table-wrap {
  margin-top: 0;
}

.ip-card__agent {
  padding: 10px 14px;
  border-left: 1px solid var(--td-component-stroke);
}

.ip-card__agent .agent-conn-facts,
.ip-card__agent .agent-conn-metrics {
  padding: 8px 0;
}

.ip-card__agent .agent-conn-actions {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 8px 0 0;
  border-top: 0;
  background: none;
}

.agent-capture {
  margin-left: auto;
  color: var(--td-text-color-placeholder);
  font-size: 11px;
  white-space: nowrap;
}

.agent-conn-disk {
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 2px;
  white-space: nowrap;
}

/* BAS_HOME 的值：等宽字体便于辨认路径，过长时省略。 */
.agent-conn-home {
  flex: 1 1 auto;
  min-width: 0;
  overflow: hidden;
  color: var(--td-text-color-secondary);
  font-family: 'Andale Mono', ui-monospace, monospace;
  font-size: 11px;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.agent-conn-facts,
.agent-conn-metrics {
  margin: 0;
  padding: 8px 12px;
  border-top: 1px solid var(--td-component-stroke);
}

.agent-conn-row {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 12px;
  padding: 2px 0;
}

.agent-conn-row dt {
  flex: 0 0 auto;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

.agent-conn-row dd {
  min-width: 0;
  margin: 0;
  overflow-wrap: anywhere;
  color: var(--td-text-color-primary);
  font-size: 12px;
  text-align: right;
}

.agent-conn-actions {
  display: flex;
  gap: 8px;
  padding: 8px 12px;
  border-top: 1px solid var(--td-component-stroke);
  background: var(--td-bg-color-container-hover);
}

.instance-table-wrap {
  margin-top: 8px;
  overflow-x: auto;
}

.instance-table {
  width: 100%;
  min-width: 680px;
  border-collapse: collapse;
  font-size: 13px;
}

.instance-table th,
.instance-table td {
  padding: 8px 10px;
  border-top: 1px solid var(--td-component-stroke);
  text-align: left;
  vertical-align: middle;
}

.instance-table th {
  color: var(--td-text-color-placeholder);
  font-size: 12px;
  font-weight: 500;
  white-space: nowrap;
}

.instance-col-index {
  width: 28px;
}

.instance-col-port {
  width: 52px;
}

.instance-col-memory {
  width: 60px;
  text-align: right !important;
}

.instance-memory {
  color: var(--td-text-color-secondary);
  font-variant-numeric: tabular-nums;
  text-align: right !important;
  white-space: nowrap;
}

.instance-col-actions {
  width: 1%;
  text-align: right !important;
}

.instance-table tbody tr {
  position: relative;
}

.instance-action-menu {
  display: flex;
  justify-content: flex-end;
  gap: 4px;
}

@media (hover: hover) {
  .instance-action-menu {
    position: absolute;
    right: 8px;
    top: 50%;
    z-index: 2;
    padding: 4px 6px;
    border: 1px solid var(--td-component-stroke);
    border-radius: 6px;
    opacity: 0;
    pointer-events: none;
    background: var(--td-bg-color-container);
    box-shadow: 0 2px 8px rgb(0 0 0 / 8%);
    transform: translateY(-50%);
    transition: opacity 0.15s ease;
  }

  .instance-table tbody tr:hover .instance-action-menu,
  .instance-table tbody tr:focus-within .instance-action-menu {
    opacity: 1;
    pointer-events: auto;
  }
}

.instance-index {
  color: var(--td-text-color-placeholder);
  font-variant-numeric: tabular-nums;
  text-align: right !important;
}

.instance-name-link {
  color: var(--td-brand-color);
  text-decoration: none;
}

.instance-name-link:hover {
  text-decoration: underline;
}

.instance-name {
  max-width: 220px;
  font-weight: 600;
}

.instance-name__stack {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 2px;
  min-width: 0;
}

.instance-name-link {
  max-width: 100%;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.instance-status {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  white-space: nowrap;
  font-size: 12px;
}

.instance-state-dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--td-text-color-placeholder);
}

.instance-status.is-running .instance-state-dot {
  background: var(--td-success-color);
}

.instance-status.is-stopped .instance-state-dot {
  background: var(--td-warning-color);
}

.instance-status.is-error .instance-state-dot {
  background: var(--td-error-color);
}

.instance-state-label {
  color: var(--td-text-color-primary);
}

.instance-status.is-stopped .instance-state-label,
.instance-status.is-error .instance-state-label {
  color: var(--td-text-color-secondary);
}


.instance-apps {
  min-width: 0;
  color: var(--td-text-color-secondary);
  font-size: 12px;
}

.instance-app {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 2px 6px;
  padding: 1px 0;
}

.instance-app code {
  padding: 0 4px;
  border-radius: 3px;
  background: var(--td-bg-color-container-hover);
  font-family: 'Andale Mono', ui-monospace, monospace;
  font-size: 11px;
}

.instance-app-title {
  color: var(--td-text-color-primary);
}

.instance-app-uri {
  min-width: 0;
  overflow-wrap: anywhere;
  color: var(--td-text-color-placeholder);
  font-family: 'Andale Mono', ui-monospace, monospace;
  font-size: 11px;
}

.instance-actions {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  flex-shrink: 0;
  gap: 6px;
  white-space: nowrap;
}

.log-toolbar {
  align-items: stretch;
  margin-bottom: 12px;
}

.log-toolbar :deep(.t-input) {
  flex: 1 1 0;
  min-width: 0;
}

.log-toolbar :deep(.t-button) {
  flex: 0 0 auto;
}

.log-status {
  display: flex;
  align-items: center;
  gap: 8px;
  min-height: 24px;
  margin-bottom: 8px;
}

.log-meta {
  margin-bottom: 8px;
  color: var(--td-text-color-secondary);
  font-size: 13px;
}

.agent-log {
  max-height: 520px;
  margin: 0;
  overflow: auto;
  padding: 12px;
  border-radius: 6px;
  background: var(--td-bg-color-container-hover);
  font-family: 'Andale Mono', ui-monospace, monospace;
  font-size: 12px;
  line-height: 1.5;
  white-space: pre-wrap;
  word-break: break-all;
}

.service-error-detail {
  margin: 0 0 12px;
  color: var(--td-text-color-primary);
  white-space: pre-wrap;
  word-break: break-word;
}


.agent-summary {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 0;
  margin: 0 0 12px;
  padding: 9px 14px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container-hover);
}

.summary-section {
  display: flex;
  align-items: center;
  min-width: 0;
  gap: 8px;
  padding: 2px 16px;
  border-left: 1px solid var(--td-component-stroke);
}

.summary-section:first-child {
  padding-left: 0;
  border-left: 0;
}

.summary-label {
  color: var(--td-text-color-secondary);
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0.04em;
  text-transform: uppercase;
}

.summary-section strong {
  font-size: 14px;
  white-space: nowrap;
}

.summary-meta {
  color: var(--td-text-color-secondary);
  font-size: 12px;
  white-space: nowrap;
}

.summary-address {
  max-width: 260px;
  overflow: hidden;
  text-overflow: ellipsis;
}

.summary-section .t-button {
  margin-left: 2px;
}

.summary-error {
  margin: -4px 0 12px;
  color: var(--td-error-color);
  font-size: 12px;
}

@media (max-width: 760px) {
  .agent-summary {
    align-items: flex-start;
    flex-direction: column;
    gap: 8px;
  }

  .summary-section {
    width: 100%;
    padding-left: 0;
    border-left: 0;
  }

  .summary-section strong,
  .summary-meta {
    white-space: normal;
  }

  .summary-address {
    max-width: none;
  }

  .ip-card__body {
    grid-template-columns: 1fr;
  }

  .ip-card__agent {
    border-top: 1px solid var(--td-component-stroke);
    border-left: 0;
  }

  .agent-card-head,
  .log-toolbar {
    align-items: flex-start;
    flex-direction: column;
  }

  .agent-title-row {
    align-items: flex-start;
    flex-wrap: wrap;
  }
}
</style>
