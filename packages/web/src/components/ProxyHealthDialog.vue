<template>
  <t-dialog
    v-model:visible="visible"
    header="代理后端健康"
    width="960px"
    :footer="false"
    destroy-on-close
  >
    <div class="proxy-health">
      <div class="proxy-health__actions">
        <span>按代理节点汇总 HAProxy 后端状态；单台 server 异常不等于端点故障。</span>
        <t-button size="small" variant="outline" :loading="refreshing" @click="refresh">
          请求节点上报
        </t-button>
      </div>
      <t-alert v-if="error" theme="error" :message="error" class="proxy-health__alert" />
      <p v-if="!loading && nodes.length === 0" class="proxy-health__empty">
        暂无端点健康数据（节点未上报，或当前不在采样窗口内）。
      </p>
      <div v-for="node in nodes" :key="node.ip" class="proxy-health__node">
        <div class="proxy-health__head">
          <strong>{{ node.ip }}</strong>
          <span class="proxy-health__endpoints">{{ endpointNames(node) }}</span>
          <span class="proxy-health__meta">{{ node.online ? '在线' : '离线' }} · {{ ageText(node) }}</span>
          <t-tag :theme="nodeTheme(node)" variant="light">{{ nodeLabel(node) }}</t-tag>
        </div>
        <p v-if="!node.available" class="proxy-health__empty">
          {{ node.sampledAt ? '统计不可用：HAProxy stats socket 不可读。' : '代理状态未上报。' }}
        </p>
        <table v-else-if="node.servers.length > 0" class="proxy-health__table">
          <thead>
            <tr><th>后端</th><th>服务器</th><th>地址</th><th>状态</th><th>检查</th><th>持续</th></tr>
          </thead>
          <tbody>
            <tr v-for="server in node.servers" :key="server.backend + '/' + server.name">
              <td>{{ server.backend || '—' }}</td>
              <td>{{ server.name || '—' }}</td>
              <td><code>{{ server.addr || '—' }}</code></td>
              <td><t-tag :theme="serverTheme(server)" variant="light">{{ server.status || '—' }}</t-tag></td>
              <td>{{ server.checkStatus || '—' }}</td>
              <td>{{ durationText(server.lastChangeSeconds) }}</td>
            </tr>
          </tbody>
        </table>
        <p v-else class="proxy-health__empty">该节点没有后端 server 数据。</p>
        <p v-if="node.truncated" class="proxy-health__empty">行数过多，仅显示前 200 个后端 server。</p>
      </div>
    </div>
  </t-dialog>
</template>

<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import {
  getProjectEndpointHealth,
  requestAgentHealth,
  type AgentProxyServer,
  type EndpointHealthNode,
} from '@/api/agents'

const props = defineProps<{
  project: string
  visible: boolean
}>()

const emit = defineEmits<{
  'update:visible': [value: boolean]
}>()

const visible = computed({
  get: () => props.visible,
  set: (value: boolean) => emit('update:visible', value),
})

const nodes = ref<EndpointHealthNode[]>([])
const loading = ref(false)
const refreshing = ref(false)
const error = ref('')

const delay = (milliseconds: number) => new Promise((resolve) => setTimeout(resolve, milliseconds))

const errorText = (reason: unknown) => (reason instanceof Error ? reason.message : String(reason))

async function load() {
  if (!props.project) {
    nodes.value = []
    return
  }
  loading.value = true
  error.value = ''
  try {
    nodes.value = await getProjectEndpointHealth(props.project)
  } catch (reason) {
    nodes.value = []
    error.value = `端点健康加载失败：${errorText(reason)}`
  } finally {
    loading.value = false
  }
}

async function refresh() {
  if (!props.project || refreshing.value) return
  refreshing.value = true
  error.value = ''
  try {
    await requestAgentHealth(props.project)
    for (let attempt = 0; attempt < 5; attempt += 1) {
      await delay(600)
      await load()
      if (nodes.value.some((node) => node.sampledAt)) break
    }
  } catch (reason) {
    error.value = `请求节点上报失败：${errorText(reason)}`
  } finally {
    refreshing.value = false
  }
}

watch(
  () => props.visible,
  (value) => {
    if (value) void load()
  },
)

function endpointNames(node: EndpointHealthNode): string {
  return node.endpoints
    .map((endpoint) => (endpoint.domain ? `${endpoint.name} (${endpoint.domain})` : endpoint.name))
    .join(' / ') || '未登记端点'
}

function upCount(node: EndpointHealthNode): number {
  return node.servers.filter((server) => server.status === 'UP').length
}

function nodeLabel(node: EndpointHealthNode): string {
  if (!node.available) return '统计不可用'
  const up = upCount(node)
  if (node.servers.length === 0) return '无后端数据'
  if (up === 0) return '后端全部异常'
  if (up < node.servers.length) return '部分后端异常'
  return '后端正常'
}

function nodeTheme(node: EndpointHealthNode): 'success' | 'warning' | 'danger' | 'default' {
  if (!node.available) return 'default'
  const up = upCount(node)
  if (node.servers.length === 0) return 'default'
  if (up === 0) return 'danger'
  if (up < node.servers.length) return 'warning'
  return 'success'
}

function serverTheme(server: AgentProxyServer): 'success' | 'warning' | 'danger' | 'default' {
  switch (server.status) {
    case 'UP':
      return 'success'
    case 'DOWN':
      return 'danger'
    case 'MAINT':
    case 'NOLB':
    case 'DRAIN':
      return 'warning'
    default:
      return 'default'
  }
}

function ageText(node: EndpointHealthNode): string {
  if (!node.sampledAt) return '无采样'
  if (node.ageSeconds < 0) return '采样时间未知'
  return `最后采样 ${durationText(node.ageSeconds)}前${node.online ? '' : '（节点离线）'}`
}

function durationText(seconds?: number): string {
  if (seconds === undefined || seconds < 0) return '—'
  if (seconds < 60) return '刚刚'
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return `${minutes} 分钟`
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return `${hours} 小时`
  return `${Math.floor(hours / 24)} 天`
}
</script>

<style scoped>
.proxy-health {
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.proxy-health__actions {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  color: var(--td-text-color-secondary);
  font-size: 13px;
}

.proxy-health__alert {
  margin: 0;
}

.proxy-health__node + .proxy-health__node {
  padding-top: 12px;
  border-top: 1px solid var(--td-component-stroke);
}

.proxy-health__head {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 8px 12px;
}

.proxy-health__endpoints,
.proxy-health__meta {
  color: var(--td-text-color-secondary);
  font-size: 13px;
}

.proxy-health__empty {
  margin: 6px 0 0;
  color: var(--td-text-color-placeholder);
  font-size: 13px;
}

.proxy-health__table {
  width: 100%;
  margin-top: 8px;
  border-collapse: collapse;
  font-size: 13px;
}

.proxy-health__table th,
.proxy-health__table td {
  padding: 6px 8px;
  border-bottom: 1px solid var(--td-component-stroke);
  text-align: left;
}

.proxy-health__table th {
  color: var(--td-text-color-secondary);
  font-weight: 500;
}

.proxy-health__table code {
  font-size: 12px;
}
</style>
