<template>
  <section class="page-panel">
    <div class="page-head">
      <div class="detail-heading">
        <div class="title-row">
          <h2 class="page-title">{{ projectTitle }}</h2>
          <p class="page-subtitle">{{ doc?.project.title || 'Micdn 部署配置' }}</p>
          <router-link class="title-back" to="/config/org-config?tab=projects">← 返回配置管理</router-link>
        </div>
      </div>
      <div class="page-actions">
        <t-button variant="outline" @click="router.push('/micdn/components')">组件目录</t-button>
        <t-button variant="outline" :loading="creating" :disabled="!doc" @click="addConfig">新增配置</t-button>
        <t-button variant="outline" :disabled="!activeEntry" @click="copyXml">复制 XML</t-button>
        <t-button variant="outline" tag="a" :href="downloadUrl" :disabled="!activeEntry">下载 XML</t-button>
        <t-button theme="primary" :loading="saving" :disabled="!draft" @click="save">保存</t-button>
      </div>
    </div>

    <t-loading :loading="loading" show-overlay>
      <div v-if="doc" class="micdn-layout">
        <aside class="config-list">
          <button
            v-for="entry in doc.configs"
            :key="entry.id"
            type="button"
            class="config-list__item"
            :class="{ 'is-active': entry.id === activeConfigId }"
            @click="selectConfig(entry)"
          >
            <strong>{{ configLabel(entry) }}</strong>
            <span>{{ endpointLabel(entry) }}</span>
            <small>{{ entry.config.listen || '0.0.0.0:8888' }}</small>
          </button>
          <div v-if="doc.configs.length === 0" class="config-list__empty">
            还没有 Micdn 配置。每个配置按节点 IP 定义，并绑定一个或多个 endpoint。
          </div>
        </aside>

        <main class="config-editor">
          <template v-if="draft && activeEntry">
            <header class="config-editor__head">
              <div>
                <h3>{{ configLabel(activeEntry) }}</h3>
                <p>{{ endpointLabel(activeEntry) }}</p>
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
                <t-button size="small" variant="outline" theme="danger" @click="removeConfig">删除配置</t-button>
              </div>
            </header>

            <UnderlineTabs :tabs="tabs" :model-value="activeTab" @update:model-value="activeTab = $event" />

            <div class="micdn-content">
              <template v-if="activeTab === 'base'">
                <section class="config-card">
                  <header class="config-card__head">
                    <div>
                      <h3>部署目标</h3>
                      <p>节点 IP 与 endpoint 共同定义这份配置的部署范围；一个 endpoint 只能属于一份配置。</p>
                    </div>
                  </header>
                  <div class="form-grid">
                    <label class="form-field">
                      <span>Micdn 节点 IP</span>
                      <t-textarea
                        v-model="draft.hostsText"
                        :autosize="{ minRows: 2, maxRows: 5 }"
                        placeholder="一行一个局域网 IP，例如 10.0.0.31"
                      />
                    </label>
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
                      <small>这些 endpoint 会暴露本配置的全部能力：maven、npm、native、static、www、blob。</small>
                    </label>
                    <label class="form-field">
                      <span>监听地址</span>
                      <t-input v-model="draft.config.listen" placeholder="0.0.0.0:8888" />
                    </label>
                  </div>
                  <hr class="form-divider" />
                  <header class="config-card__head config-card__head--section">
                    <div>
                      <h3>仓库鉴权</h3>
                      <p>同时作用于 maven、npm、native；两个 key 都为空时不生成 auth 段。</p>
                    </div>
                  </header>
                  <div class="form-grid form-grid--base">
                    <div class="form-field">
                      <span>发布密钥 publish-key</span>
                      <t-input
                        v-model="authDraft.publishKey"
                        type="password"
                        :placeholder="draft.config.auth.publishKeySet ? '已设置，留空保持不变' : '未设置'"
                        clearable
                      />
                      <t-checkbox v-if="draft.config.auth.publishKeySet" v-model="clearPublishKey">清空发布密钥</t-checkbox>
                    </div>
                    <div class="form-field">
                      <span>下载密钥 download-key</span>
                      <t-input
                        v-model="authDraft.downloadKey"
                        type="password"
                        :placeholder="draft.config.auth.downloadKeySet ? '已设置，留空保持不变' : '未设置'"
                        clearable
                      />
                      <div class="form-field__actions">
                        <t-button size="small" variant="text" @click="generateDownloadKey">
                          {{ draft.config.auth.downloadKeySet ? '重新生成' : '生成' }}
                        </t-button>
                        <t-checkbox v-if="draft.config.auth.downloadKeySet" v-model="clearDownloadKey">清空下载密钥</t-checkbox>
                      </div>
                    </div>
                    <label class="form-field">
                      <span>上传大小上限</span>
                      <t-input v-model="draft.config.auth.maxSize" placeholder="64M" />
                    </label>
                  </div>
                </section>

                <section class="config-card">
                  <header class="config-card__head">
                    <div>
                      <h3>Blob 存储</h3>
                      <p>
                        bucket 名称固定为 Project <code>qualifiedName</code>，本地目录固定为 <code>~/blob</code>；
                        图片同站匿名读取固定开启，只可调整上传大小上限。
                      </p>
                    </div>
                  </header>
                  <div class="form-grid form-grid--base">
                    <div class="form-field">
                      <span>Bucket 名称</span>
                      <code class="blob-readonly">{{ doc.project.qualifiedName }}</code>
                    </div>
                    <div class="form-field">
                      <span>Bucket Key</span>
                      <code class="blob-readonly">{{ doc.project.keyMasked || '未设置' }}</code>
                      <small v-if="doc.project.keySet">来自 Project key，仅显示首尾字符。</small>
                      <small v-else class="danger-text">当前 Project 没有 key，不会生成 Blob。</small>
                    </div>
                    <label class="form-field">
                      <span>上传大小上限</span>
                      <t-input v-model="draft.config.blob.maxSize" placeholder="100M" />
                    </label>
                  </div>
                </section>

                <section class="config-card">
                  <header class="config-card__head">
                    <div>
                      <h3>仓库</h3>
                      <p>Maven、NPM、Native 固定启用；本地目录固定为 <code>~/maven</code>、<code>~/npm</code>、<code>~/native</code>，只需配置上游。</p>
                    </div>
                  </header>
                  <div class="repo-config">
                    <div class="repo-config__row">
                      <div class="repo-config__head">
                        <strong>Maven</strong>
                      </div>
                      <div class="repo-config__body">
                        <label class="form-field">
                          <span>SNAPSHOT 上游</span>
                          <t-input v-model="draft.config.maven.snapshotRemote" readonly size="small" />
                        </label>
                        <label class="form-field repo-config__wide">
                          <span>
                            正式版上游
                            <t-button size="small" variant="text" @click="resetMavenRemotes">恢复默认</t-button>
                          </span>
                          <t-textarea
                            v-model="draft.mavenRemotesText"
                            :autosize="{ minRows: 2, maxRows: 4 }"
                            placeholder="一行一个 URL，按优先级排序"
                          />
                        </label>
                      </div>
                    </div>

                    <div class="repo-config__row">
                      <div class="repo-config__head">
                        <strong>NPM</strong>
                      </div>
                      <div class="repo-config__body">
                        <label class="form-field">
                          <span>开发版上游</span>
                          <t-input v-model="draft.config.npm.devRemote" readonly size="small" />
                          <span class="form-hint">保存当前访问地址的 <code>{origin}/npm</code></span>
                        </label>
                        <label class="form-field repo-config__wide">
                          <span>
                            正式版上游
                            <t-button size="small" variant="text" @click="resetNpmRemotes">恢复默认</t-button>
                          </span>
                          <t-textarea
                            v-model="draft.npmRemotesText"
                            :autosize="{ minRows: 2, maxRows: 4 }"
                            placeholder="留空使用 npmmirror + npmjs；一行一个 URL"
                          />
                        </label>
                      </div>
                    </div>

                    <div class="repo-config__row">
                      <div class="repo-config__head">
                        <strong>Native</strong>
                      </div>
                      <div class="repo-config__body">
                        <label class="form-field">
                          <span>中心上游</span>
                          <t-input :model-value="nativeUpstream" readonly size="small" />
                          <span class="form-hint">本地 <code>~/native</code> 缺失时自动回源，无需保存</span>
                        </label>
                      </div>
                    </div>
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
                      <p>预览中的密钥已脱敏；保存后自动刷新，下载得到真实配置。</p>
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

          <t-empty v-else description="新增一份 Micdn 配置开始配置" />
        </main>
      </div>
      <t-empty v-else-if="!loading" description="未找到 Project" />
    </t-loading>
  </section>
</template>

<script setup lang="ts">
import { UnderlineTabs, type UnderlineTabItem } from '@beangle/bui-vue'
import { DialogPlugin, MessagePlugin } from 'tdesign-vue-next'
import { computed, onMounted, reactive, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import MicdnBindingEditor from '@/components/MicdnBindingEditor.vue'
import { attributeText, listResource } from '@/api/resource'
import {
  createMicdnConfig,
  deleteMicdnConfig,
  getMicdnProject,
  micdnXmlUrl,
  reloadMicdnConfig,
  saveMicdnConfig,
  type CdnComponent,
  type MicdnAuthConfig,
  type MicdnBinding,
  type MicdnConfig,
  type MicdnConfigEntry,
  type MicdnProjectDocument,
} from '@/api/micdn'

interface DraftConfig {
  id: string
  hostsText: string
  endpointIds: string[]
  mavenRemotesText: string
  npmRemotesText: string
  config: MicdnConfig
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
const activeConfigId = ref('')
const draft = ref<DraftConfig>()
const loading = ref(false)
const saving = ref(false)
const creating = ref(false)
const reloading = ref(false)
const activeTab = ref(initialTab())
const authDraft = reactive({ publishKey: '', downloadKey: '' })
const clearPublishKey = ref(false)
const clearDownloadKey = ref(false)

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
const nativeUpstream = computed(() => `${window.location.origin}/native`)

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
    hostsText: entry.hosts.join('\n'),
    endpointIds: [...entry.endpointIds],
    mavenRemotesText: (entry.config.maven.remotes || []).join('\n'),
    npmRemotesText: (entry.config.npm.remotes || []).join('\n'),
    config: structuredClone(entry.config),
    bindings: entry.bindings.map((binding) => ({ ...binding })),
  }
  draft.value.config.maven.snapshotRemote = `${window.location.origin}/maven`
  draft.value.config.npm.devRemote = `${window.location.origin}/npm`
  authDraft.publishKey = ''
  authDraft.downloadKey = ''
  clearPublishKey.value = false
  clearDownloadKey.value = false
  if (route.query.config !== entry.id)
    void router.replace({ path: route.path, query: { ...route.query, config: entry.id } })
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

async function load() {
  loading.value = true
  try {
    const project = await getMicdnProject(projectId)
    await loadEndpoints()
    applyDocument(project)
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '加载 Micdn 配置失败')
  } finally {
    loading.value = false
  }
}

function lines(value: string): string[] {
  return value
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.length > 0)
}

function outgoingConfig(): MicdnConfig {
  if (!draft.value)
    throw new Error('没有选中的配置')
  const next = structuredClone(draft.value.config)
  next.maven.remotes = lines(draft.value.mavenRemotesText)
  next.npm.remotes = lines(draft.value.npmRemotesText)

  const auth: MicdnAuthConfig = { maxSize: next.auth.maxSize }
  if (clearPublishKey.value) auth.publishKey = ''
  else if (authDraft.publishKey.length > 0) auth.publishKey = authDraft.publishKey
  if (clearDownloadKey.value) auth.downloadKey = ''
  else if (authDraft.downloadKey.length > 0) auth.downloadKey = authDraft.downloadKey
  next.auth = auth
  return next
}

const defaultMavenRemotes = [
  'https://repo1.maven.org/maven2',
  'https://maven.aliyun.com/nexus/content/groups/public',
]
const defaultNpmRemotes = [
  'https://registry.npmmirror.com',
  'https://registry.npmjs.org',
]

function resetMavenRemotes() {
  if (!draft.value) return
  draft.value.mavenRemotesText = defaultMavenRemotes.join('\n')
  MessagePlugin.success('已填入 Maven 默认上游')
}

function resetNpmRemotes() {
  if (!draft.value) return
  draft.value.npmRemotesText = defaultNpmRemotes.join('\n')
  MessagePlugin.success('已填入 NPM 默认上游')
}

function randomDownloadSuffix(): string {
  const bytes = new Uint8Array(8)
  crypto.getRandomValues(bytes)
  return Array.from(bytes, (value) => value.toString(16).padStart(2, '0')).join('')
}

function applyGeneratedDownloadKey() {
  const qualifiedName = doc.value?.project.qualifiedName || doc.value?.project.name || projectId
  authDraft.downloadKey = `${qualifiedName}.${randomDownloadSuffix()}`
  clearDownloadKey.value = false
  MessagePlugin.success('已生成下载密钥；保存后生效')
}

function generateDownloadKey() {
  if (!draft.value?.config.auth.downloadKeySet || clearDownloadKey.value) {
    applyGeneratedDownloadKey()
    return
  }
  const dialog = DialogPlugin.confirm({
    header: '重新生成下载密钥',
    body: '旧密钥会立即失效，所有使用旧 server.xml 的节点需要重新拉取配置。确定继续？',
    onConfirm: () => {
      dialog.destroy()
      applyGeneratedDownloadKey()
    },
  })
}

async function addConfig() {
  creating.value = true
  try {
    const payload = await createMicdnConfig(projectId)
    const created = payload.configs[payload.configs.length - 1]
    applyDocument(payload, created?.id)
    MessagePlugin.success('已新增配置；填写节点 IP 和 endpoint 后保存')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '新增 Micdn 配置失败')
  } finally {
    creating.value = false
  }
}

async function save() {
  if (!draft.value) return
  if (lines(draft.value.hostsText).length === 0) {
    MessagePlugin.error('至少填写一个 Micdn 节点 IP')
    return
  }
  if (draft.value.endpointIds.length === 0) {
    MessagePlugin.error('至少绑定一个 endpoint')
    return
  }
  saving.value = true
  try {
    const payload = await saveMicdnConfig(projectId, draft.value.id, {
      hosts: lines(draft.value.hostsText),
      endpointIds: draft.value.endpointIds,
      config: outgoingConfig(),
      bindings: draft.value.bindings.map((binding) => ({
        componentId: binding.componentId,
      })),
    })
    applyDocument(payload, draft.value.id)
    MessagePlugin.success('Micdn 配置已保存')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '保存 Micdn 配置失败')
  } finally {
    saving.value = false
  }
}

function removeConfig() {
  if (!draft.value) return
  const current = draft.value
  const dialog = DialogPlugin.confirm({
    header: '删除 Micdn 配置',
    body: `删除 ${configLabel(activeEntry.value!)} 后，绑定到它的 endpoint 将不再暴露 maven/npm/static/www。确定继续？`,
    onConfirm: async () => {
      dialog.destroy()
      try {
        await deleteMicdnConfig(projectId, current.id)
        applyDocument(await getMicdnProject(projectId))
        MessagePlugin.success('Micdn 配置已删除')
      } catch (error) {
        MessagePlugin.error(error instanceof Error ? error.message : '删除 Micdn 配置失败')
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

onMounted(load)
</script>

<style scoped>
.page-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}

.micdn-layout {
  display: grid;
  grid-template-columns: 240px minmax(0, 1fr);
  gap: 16px;
  margin-top: 16px;
}

.config-list {
  display: flex;
  flex-direction: column;
  gap: 8px;
  align-self: start;
}

.config-list__item {
  display: flex;
  min-width: 0;
  flex-direction: column;
  gap: 3px;
  padding: 10px 12px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
  color: var(--td-text-color-primary);
  text-align: left;
  cursor: pointer;
}

.config-list__item:hover {
  border-color: var(--td-brand-color);
}

.config-list__item.is-active {
  border-color: var(--td-brand-color);
  background: var(--td-brand-color-light);
}

.config-list__item strong,
.config-list__item span,
.config-list__item small {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.config-list__item strong {
  font-size: 13px;
}

.config-list__item span {
  color: var(--td-text-color-secondary);
  font-size: 12px;
}

.config-list__item small {
  color: var(--td-text-color-placeholder);
  font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', monospace;
  font-size: 11px;
}

.config-list__empty {
  padding: 12px;
  border: 1px dashed var(--td-component-stroke);
  border-radius: 6px;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
  line-height: 1.6;
}

.config-editor {
  min-width: 0;
}

.config-editor__head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16px;
  margin-bottom: 8px;
}

.config-editor__head h3 {
  margin: 0;
  font-size: 15px;
}

.config-editor__head p {
  margin: 2px 0 0;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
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

.repo-config {
  display: grid;
  gap: 10px;
  padding: 16px;
}

.repo-config__row {
  padding: 10px 12px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
}

.repo-config__head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  margin-bottom: 8px;
}

.repo-config__body {
  display: grid;
  grid-template-columns: minmax(180px, 0.7fr) minmax(0, 1.3fr);
  gap: 8px 12px;
  align-items: start;
}

.repo-config__wide {
  min-width: 0;
}

.repo-config .form-field {
  gap: 4px;
}

.repo-config :deep(.t-textarea__inner) {
  min-height: 54px;
}

@media (max-width: 980px) {
  .micdn-layout {
    grid-template-columns: 1fr;
  }

  .config-list {
    flex-direction: row;
    flex-wrap: wrap;
  }

  .config-list__item {
    flex: 1 1 180px;
  }
}

@media (max-width: 860px) {
  .form-grid,
  .form-grid--base,
  .repo-config__body {
    grid-template-columns: 1fr;
  }
}
</style>
