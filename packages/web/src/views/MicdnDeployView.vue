<template>
  <section class="page-panel">
    <div class="page-head">
      <div class="detail-heading">
        <div class="title-row">
          <h2 class="page-title">{{ projectTitle }}</h2>
          <p class="page-subtitle">{{ doc?.project.title || 'Micdn 部署' }}</p>
          <router-link class="title-back" to="/config/org-config?tab=projects">← 返回配置管理</router-link>
        </div>
      </div>
      <div class="page-actions">
        <t-button variant="outline" @click="openConfig">项目设置</t-button>
        <t-button variant="outline" @click="router.push('/micdn/components')">组件目录</t-button>
        <t-button variant="outline" :loading="creating" :disabled="!doc" @click="addConfig">新增部署</t-button>
        <t-button variant="outline" :disabled="!activeEntry" @click="copyXml">复制 XML</t-button>
        <t-button variant="outline" tag="a" :href="downloadUrl" :disabled="!activeEntry">下载 XML</t-button>
        <t-button theme="primary" :loading="saving" :disabled="!draft" @click="save">保存部署</t-button>
      </div>
    </div>

    <t-loading :loading="loading" show-overlay>
      <main v-if="doc" class="config-editor">
        <template v-if="draft && activeEntry">
          <div ref="configSwitchEl" class="config-switch">
            <button
              type="button"
              class="config-switch__trigger"
              :aria-expanded="configMenuOpen"
              aria-haspopup="listbox"
              :disabled="doc.configs.length < 2"
              @click="configMenuOpen = !configMenuOpen"
            >
              <span class="config-switch__title">{{ configLabel(activeEntry) }}</span>
              <span class="config-switch__meta">{{ endpointLabel(activeEntry) }}</span>
              <ChevronDownIcon
                v-if="doc.configs.length > 1"
                class="config-switch__chevron"
                :class="{ 'is-open': configMenuOpen }"
              />
            </button>
            <div v-if="configMenuOpen" class="config-switch__menu" role="listbox" aria-label="选择 Micdn 配置">
              <button
                v-for="entry in doc.configs"
                :key="entry.id"
                type="button"
                class="config-switch__option"
                :class="{ 'is-selected': entry.id === activeConfigId }"
                role="option"
                :aria-selected="entry.id === activeConfigId"
                @click="chooseConfig(entry)"
              >
                <span class="config-switch__option-label">
                  <strong>{{ configLabel(entry) }}</strong>
                  <span>{{ endpointLabel(entry) }}</span>
                </span>
                <small>{{ entry.config.listen || '0.0.0.0:8888' }}</small>
                <CheckIcon v-if="entry.id === activeConfigId" class="config-switch__check" />
              </button>
            </div>
            <div class="config-editor__actions">
              <t-button
                size="small"
                variant="outline"
                :loading="reloading"
                :disabled="activeEntry.hosts.length === 0"
                @click="reloadConfig"
              >
                Reload
              </t-button>
              <t-button size="small" variant="outline" theme="danger" @click="removeConfig">删除部署</t-button>
            </div>
          </div>

          <UnderlineTabs :tabs="tabs" :model-value="activeTab" @update:model-value="activeTab = $event" />

          <div class="micdn-content">
            <template v-if="activeTab === 'base'">
              <section class="config-card">
                <header class="config-card__head">
                  <div>
                    <h3>部署目标</h3>
                    <p>节点与 endpoint 决定部署范围；endpoint 不可复用。</p>
                  </div>
                </header>
                <div class="form-grid">
                  <div class="form-field">
                    <span>Micdn 节点</span>
                    <NodePicker
                      v-model="draft.hostIps"
                      :options="hostOptions"
                      :placeholder="hostRows.length > 0 ? '选择运行 micdn 的节点' : '当前 Project 还没有主机'"
                      empty-text="当前 Project 还没有主机，先到「配置管理 → 主机」添加。"
                    />
                  </div>
                  <label class="form-field">
                    <span>暴露到 endpoint</span>
                    <t-select
                      v-model="draft.endpointIds"
                      multiple
                      filterable
                      clearable
                      :options="endpointOptions"
                      placeholder="选择一个或多个 endpoint"
                    />
                  </label>
                  <label class="form-field">
                    <span>监听地址</span>
                    <t-input v-model="draft.config.listen" placeholder="0.0.0.0:8888" />
                  </label>
                </div>
              </section>
            </template>

            <template v-else-if="activeTab === 'static'">
              <MicdnBindingEditor v-model="draft.bindings" kind="static_bundle" :components="components" />
            </template>

            <template v-else-if="activeTab === 'www'">
              <MicdnBindingEditor v-model="draft.bindings" kind="www_doc" :components="components" />
            </template>

            <template v-else>
              <section class="preview-card">
                <header class="preview-card__head">
                  <div>
                    <h3>micdn.xml 预览</h3>
                    <p>密钥已脱敏；下载得到真实配置。</p>
                  </div>
                  <div class="preview-card__actions">
                    <t-button variant="outline" @click="copyXml">复制</t-button>
                    <t-button variant="outline" tag="a" :href="downloadUrl">下载</t-button>
                  </div>
                </header>
                <pre class="preview-code">{{ activeEntry.xml }}</pre>
              </section>
            </template>
          </div>
        </template>

        <t-empty v-else description="新增一份部署开始配置" />
      </main>
      <t-empty v-else-if="!loading" description="未找到 Project" />
    </t-loading>
  </section>
</template>

<script setup lang="ts">
import { UnderlineTabs, type UnderlineTabItem } from '@beangle/bui-vue'
import { DialogPlugin, MessagePlugin } from 'tdesign-vue-next'
import { CheckIcon, ChevronDownIcon } from 'tdesign-icons-vue-next'
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import MicdnBindingEditor from '@/components/MicdnBindingEditor.vue'
import NodePicker from '@/components/NodePicker.vue'
import { attributeText, listResource } from '@/api/resource'
import {
  createMicdnConfig,
  deleteMicdnConfig,
  getMicdnProject,
  micdnXmlUrl,
  reloadMicdnConfig,
  saveMicdnConfig,
  type CdnComponent,
  type MicdnBinding,
  type MicdnConfigEntry,
  type MicdnNodeConfig,
  type MicdnProjectDocument,
} from '@/api/micdn'

interface DraftConfig {
  id: string
  hostIps: string[]
  endpointIds: string[]
  config: MicdnNodeConfig
  bindings: MicdnBinding[]
}

const route = useRoute()
const router = useRouter()
const projectId = String(route.params.id || '')

const tabs: UnderlineTabItem[] = [
  { value: 'base', label: '基础' },
  { value: 'static', label: 'Static' },
  { value: 'www', label: 'WWW' },
  { value: 'preview', label: '预览' },
]

const doc = ref<MicdnProjectDocument>()
const components = ref<CdnComponent[]>([])
const endpointRows = ref<Array<{ value: string; label: string }>>([])
const hostRows = ref<Array<{ ip: string; label: string }>>([])
const activeConfigId = ref('')
const draft = ref<DraftConfig>()
const loading = ref(false)
const saving = ref(false)
const creating = ref(false)
const reloading = ref(false)
const activeTab = ref(initialTab())
/** 配置切换下拉：当前配置即触发器，展开后列出同一 Project 的其他配置。 */
const configMenuOpen = ref(false)
const configSwitchEl = ref<HTMLElement>()

watch(activeTab, (value) => {
  if (route.query.tab === value) return
  void router.replace({ path: route.path, query: { ...route.query, tab: value } })
})

function initialTab(): string {
  const value = route.query.tab
  const key = Array.isArray(value) ? value[0] : value
  return key && tabs.some((tab) => tab.value === key) ? key : 'base'
}

const projectTitle = computed(() => doc.value?.project.qualifiedName || doc.value?.project.name || 'Micdn 配置')
const activeEntry = computed(() => doc.value?.configs.find((entry) => entry.id === activeConfigId.value))
const downloadUrl = computed(() =>
  activeEntry.value ? micdnXmlUrl(projectId, activeEntry.value.id) : '#',
)
const endpointOptions = computed(() => endpointRows.value.map((endpoint) => ({
  ...endpoint,
  disabled: (doc.value?.configs ?? []).some(
    (entry) => entry.id !== activeConfigId.value && entry.endpointIds.includes(endpoint.value),
  ),
})))
/**
 * 节点候选来自当前 Project 的 hosts，按 IP 存库；已被其他配置占用的 IP 置灰。
 * 已经保存但后来从主机列表移除的 IP 仍以「不在主机列表」保留，便于移除，不至于静默丢失。
 */
const hostOptions = computed(() => {
  const usedByOthers = new Set<string>()
  for (const entry of doc.value?.configs ?? []) {
    if (entry.id !== activeConfigId.value) entry.hosts.forEach((ip) => usedByOthers.add(ip))
  }
  const known = new Set(hostRows.value.map((host) => host.ip))
  const options = hostRows.value.map((host) => ({
    value: host.ip,
    label: host.label,
    disabled: usedByOthers.has(host.ip),
  }))
  for (const ip of draft.value?.hostIps ?? []) {
    if (!known.has(ip)) options.push({ value: ip, label: `${ip} · 不在主机列表`, disabled: usedByOthers.has(ip) })
  }
  return options
})
function configLabel(entry: MicdnConfigEntry): string {
  return entry.hosts.length > 0 ? entry.hosts.join(', ') : `配置 ${entry.id}`
}

function endpointLabel(entry: MicdnConfigEntry): string {
  return entry.endpoints.length > 0
    ? entry.endpoints.map((endpoint) => endpoint.name).join(', ')
    : '未绑定 endpoint'
}

function selectConfig(entry: MicdnConfigEntry) {
  activeConfigId.value = entry.id
  draft.value = {
    id: entry.id,
    hostIps: [...entry.hosts],
    endpointIds: [...entry.endpointIds],
    config: structuredClone(entry.config),
    bindings: entry.bindings.map((binding) => ({ ...binding })),
  }
  if (route.query.config !== entry.id)
    void router.replace({ path: route.path, query: { ...route.query, config: entry.id } })
}

function chooseConfig(entry: MicdnConfigEntry) {
  selectConfig(entry)
  configMenuOpen.value = false
}

function onDocumentClick(event: MouseEvent) {
  if (!configMenuOpen.value) return
  const target = event.target
  if (target instanceof Node && configSwitchEl.value?.contains(target)) return
  configMenuOpen.value = false
}

function onDocumentKeydown(event: KeyboardEvent) {
  if (event.key === 'Escape') configMenuOpen.value = false
}

function applyDocument(payload: MicdnProjectDocument, preferredId = '') {
  doc.value = payload
  components.value = payload.components
  const wanted = preferredId || activeConfigId.value || String(route.query.config || '')
  const next = payload.configs.find((entry) => entry.id === wanted)
    || payload.configs[0]
  if (next)
    selectConfig(next)
  else {
    activeConfigId.value = ''
    draft.value = undefined
  }
}

async function loadEndpoints() {
  const page = await listResource('/endpoints', {
    filters: { 'endpoint.project.id': projectId },
    pageSize: 200,
  })
  endpointRows.value = page.rows
    .map((row) => ({
      value: row.id,
      label: `${attributeText(row.attributes.name)}${attributeText(row.attributes.domain) ? ` · ${attributeText(row.attributes.domain)}` : ''}`,
    }))
    .sort((a, b) => a.label.localeCompare(b.label))
}

async function loadHosts() {
  const page = await listResource('/hosts', {
    filters: { 'host.project.id': projectId },
    pageSize: 500,
    sort: 'name',
  })
  hostRows.value = page.rows
    .map((row) => {
      const ip = attributeText(row.attributes.ip)
      const name = attributeText(row.attributes.name)
      return { ip, label: name ? `${name} · ${ip}` : ip }
    })
    .filter((host) => host.ip.length > 0)
}

async function load() {
  loading.value = true
  try {
    const project = await getMicdnProject(projectId)
    await Promise.all([loadEndpoints(), loadHosts()])
    applyDocument(project)
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '加载 Micdn 配置失败')
  } finally {
    loading.value = false
  }
}

function outgoingConfig(): MicdnNodeConfig {
  if (!draft.value)
    throw new Error('没有选中的配置')
  return { listen: draft.value.config.listen }
}

function openConfig() {
  void router.push(`/micdn/projects/${projectId}/config`)
}

async function addConfig() {
  creating.value = true
  try {
    const payload = await createMicdnConfig(projectId)
    const created = payload.configs[payload.configs.length - 1]
    applyDocument(payload, created?.id)
    MessagePlugin.success('已新增部署；选择节点和 endpoint 后保存')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '新增 Micdn 部署失败')
  } finally {
    creating.value = false
  }
}

async function save() {
  if (!draft.value) return
  if (draft.value.hostIps.length === 0) {
    MessagePlugin.error('至少选择一个 Micdn 节点')
    return
  }
  if (draft.value.endpointIds.length === 0) {
    MessagePlugin.error('至少绑定一个 endpoint')
    return
  }
  saving.value = true
  try {
    const payload = await saveMicdnConfig(projectId, draft.value.id, {
      hosts: [...draft.value.hostIps],
      endpointIds: draft.value.endpointIds,
      config: outgoingConfig(),
      bindings: draft.value.bindings.map((binding) => ({
        componentId: binding.componentId,
      })),
    })
    applyDocument(payload, draft.value.id)
    MessagePlugin.success('Micdn 部署已保存')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '保存 Micdn 部署失败')
  } finally {
    saving.value = false
  }
}

function removeConfig() {
  if (!draft.value) return
  const current = draft.value
  const dialog = DialogPlugin.confirm({
    header: '删除 Micdn 部署',
    body: `删除 ${configLabel(activeEntry.value!)} 后，绑定到它的 endpoint 将不再暴露 maven/npm/native/blob/static/www。确定继续？`,
    onConfirm: async () => {
      dialog.destroy()
      try {
        await deleteMicdnConfig(projectId, current.id)
        applyDocument(await getMicdnProject(projectId))
        MessagePlugin.success('Micdn 部署已删除')
      } catch (error) {
        MessagePlugin.error(error instanceof Error ? error.message : '删除 Micdn 部署失败')
      }
    },
  })
}

async function reloadConfig() {
  if (!activeEntry.value) return
  reloading.value = true
  try {
    const results = await reloadMicdnConfig(projectId, activeEntry.value.id)
    const failed = results.filter((item) => !item.ok)
    if (failed.length > 0)
      MessagePlugin.error(failed.map((item) => `${item.host}: ${item.error || '失败'}`).join('\n'))
    else
      MessagePlugin.success('micdn 已 reload')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : 'Micdn reload 失败')
  } finally {
    reloading.value = false
  }
}

async function copyXml() {
  if (!activeEntry.value) return
  try {
    await navigator.clipboard.writeText(activeEntry.value.xml)
    MessagePlugin.success('已复制脱敏后的 micdn.xml')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '复制失败，请检查浏览器剪贴板权限')
  }
}

onMounted(() => {
  document.addEventListener('click', onDocumentClick)
  document.addEventListener('keydown', onDocumentKeydown)
  void load()
})

onBeforeUnmount(() => {
  document.removeEventListener('click', onDocumentClick)
  document.removeEventListener('keydown', onDocumentKeydown)
})
</script>

<style scoped>
.page-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}

.config-editor {
  margin-top: 16px;
}

/* 配置切换：当前配置即触发器，下拉里列出同一 Project 的其他配置。 */
.config-switch {
  position: relative;
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16px;
  margin-bottom: 8px;
}

.config-switch__trigger {
  display: flex;
  min-width: 0;
  max-width: min(640px, calc(100vw - 48px));
  align-items: baseline;
  gap: 10px;
  padding: 4px 8px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
  color: var(--td-text-color-primary);
  font-size: 15px;
  font-weight: 600;
  text-align: left;
  cursor: pointer;
}

.config-switch__trigger:not(:disabled):hover {
  border-color: var(--td-brand-color);
}

.config-switch__trigger:disabled {
  cursor: default;
}

.config-switch__title {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.config-switch__meta {
  overflow: hidden;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
  font-weight: 400;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.config-switch__chevron {
  flex: none;
  font-size: 15px;
  color: var(--td-text-color-placeholder);
  transition: transform 0.15s ease;
}

.config-switch__chevron.is-open {
  transform: rotate(180deg);
}

.config-switch__menu {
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

.config-switch__option {
  display: flex;
  width: 100%;
  align-items: center;
  gap: 12px;
  padding: 8px 9px;
  border: 0;
  border-radius: 4px;
  background: transparent;
  color: var(--td-text-color-primary);
  font-size: 13px;
  text-align: left;
  cursor: pointer;
}

.config-switch__option:hover {
  background: var(--td-bg-color-container-hover);
}

.config-switch__option.is-selected {
  color: var(--td-brand-color);
  background: var(--td-brand-color-light);
}

.config-switch__option-label {
  display: flex;
  min-width: 0;
  flex-direction: column;
  gap: 2px;
}

.config-switch__option-label strong,
.config-switch__option-label span {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.config-switch__option-label span {
  color: var(--td-text-color-secondary);
  font-size: 12px;
}

.config-switch__option small {
  margin-left: auto;
  color: var(--td-text-color-placeholder);
  font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', monospace;
  font-size: 11px;
}

.config-switch__check {
  flex: none;
  margin-left: 8px;
  font-size: 15px;
}

.config-editor__actions {
  display: flex;
  gap: 8px;
}

.micdn-content {
  display: flex;
  flex-direction: column;
  gap: 16px;
  margin-top: 16px;
}

.config-card,
.preview-card {
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
}

.config-card__head,
.preview-card__head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16px;
  padding: 12px 16px;
  border-bottom: 1px solid var(--td-component-stroke);
}

.config-card__head > div,
.preview-card__head > div {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 3px 8px;
  min-width: 0;
}

.config-card__head h3,
.preview-card__head h3 {
  margin: 0;
  font-size: 14px;
  font-weight: 600;
}

.config-card__head p,
.preview-card__head p {
  margin: 0;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

.config-card__head code,
.preview-card__head code {
  padding: 0 3px;
  border-radius: 3px;
  background: var(--td-bg-color-container-hover);
}

.form-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 14px 18px;
  padding: 16px;
}

.form-grid--base {
  grid-template-columns: repeat(3, minmax(0, 1fr));
}

.form-divider {
  margin: 0;
  border: 0;
  border-top: 1px solid var(--td-component-stroke);
}

.form-field {
  display: flex;
  min-width: 0;
  flex-direction: column;
  gap: 6px;
  color: var(--td-text-color-primary);
  font-size: 13px;
}

.form-field > span {
  color: var(--td-text-color-secondary);
  font-size: 13px;
}

.form-field small {
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

.form-field__actions {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px 10px;
}

.blob-readonly {
  display: block;
  min-width: 0;
  color: var(--td-text-color-primary);
  font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', monospace;
  font-size: 13px;
  font-weight: 500;
  overflow-wrap: anywhere;
}

.danger-text {
  color: var(--td-error-color) !important;
}

.preview-card__actions {
  display: flex;
  gap: 8px;
}

.preview-code {
  max-height: calc(100vh - 300px);
  margin: 0;
  padding: 16px;
  overflow: auto;
  border-radius: 0 0 6px 6px;
  background: var(--td-bg-color-container-hover);
  color: var(--td-text-color-primary);
  font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', monospace;
  font-size: 12px;
  line-height: 1.6;
}

@media (max-width: 860px) {
  .form-grid,
  .form-grid--base {
    grid-template-columns: 1fr;
  }
}
</style>
