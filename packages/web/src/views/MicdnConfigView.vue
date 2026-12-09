<template>
  <section class="page-panel">
    <div class="page-head">
      <div class="detail-heading">
        <div class="title-row">
          <h2 class="page-title">{{ projectTitle }}</h2>
          <p class="page-subtitle">项目级配置：仓库、鉴权、Blob 与清理</p>
          <router-link class="title-back" to="/config/org-config?tab=projects">← 返回配置管理</router-link>
        </div>
      </div>
      <div class="page-actions">
        <t-button variant="outline" @click="openDeploy">编辑部署</t-button>
        <t-button theme="primary" :loading="saving" :disabled="!settingsDraft" @click="saveSettings">
          保存配置
        </t-button>
      </div>
    </div>

    <t-loading :loading="loading" show-overlay>
      <main v-if="doc && settingsDraft" class="config-editor">
        <section class="config-card">
          <header class="config-card__head">
            <div>
              <h3>仓库能力</h3>
              <p>关闭后整个 Project 不暴露该通道。</p>
            </div>
          </header>
          <div class="capability-grid">
            <label v-for="item in repoCapabilityItems" :key="item.value" class="capability-item">
              <t-switch v-model="settingsDraft.capabilities[item.value]" size="small" />
              <span class="capability-item__label">{{ item.label }}</span>
              <small>{{ item.hint }}</small>
            </label>
          </div>

          <hr class="form-divider" />
          <header class="config-card__head config-card__head--section">
            <div>
              <h3>开发版上游</h3>
              <p>根地址 + 固定后缀。</p>
            </div>
          </header>
          <div class="form-grid form-grid--base">
            <label class="form-field">
              <span>开发版上游根地址</span>
              <t-input v-model="settingsDraft.devRoot" placeholder="https://bas.example.com" />
              <small>
                后缀固定为 <code>/maven</code>、<code>/npm</code>、<code>/native</code>；留空不回源。
              </small>
            </label>
          </div>

          <hr class="form-divider" />
          <header class="config-card__head config-card__head--section">
            <div>
              <h3>仓库鉴权</h3>
              <p>发布密钥用于推送，下载密钥用于拉取。</p>
            </div>
          </header>
          <div class="form-grid form-grid--base">
            <div class="form-field">
              <span>发布密钥 publish-key</span>
              <t-input
                v-model="keys.publishKey"
                type="password"
                :placeholder="settingsDraft.publishKeySet ? '已设置，留空保持不变' : '未设置'"
                clearable
              />
              <t-checkbox v-if="settingsDraft.publishKeySet" v-model="keys.clearPublish">
                清空发布密钥
              </t-checkbox>
            </div>
            <div class="form-field">
              <span>下载密钥 download-key</span>
              <t-input
                v-model="keys.downloadKey"
                type="password"
                :placeholder="settingsDraft.downloadKeySet ? '已设置，留空保持不变' : '未设置'"
                clearable
              />
              <div class="form-field__actions">
                <t-button size="small" variant="text" @click="generateDownloadKey">
                  {{ settingsDraft.downloadKeySet ? '重新生成' : '生成' }}
                </t-button>
                <t-checkbox v-if="settingsDraft.downloadKeySet" v-model="keys.clearDownload">
                  清空下载密钥
                </t-checkbox>
              </div>
            </div>
            <label class="form-field">
              <span>仓库上传大小上限</span>
              <t-input v-model="settingsDraft.authMaxSize" placeholder="64M" />
            </label>
          </div>

          <hr class="form-divider" />
          <header class="config-card__head config-card__head--section">
            <div>
              <h3>仓库上游</h3>
              <p>正式版回源，留空用默认。</p>
            </div>
          </header>
          <div class="form-grid">
            <label class="form-field">
              <span>
                Maven 正式版上游
                <t-button size="small" variant="text" @click="resetMavenRemotes">恢复默认</t-button>
              </span>
              <t-textarea
                v-model="settingsDraft.mavenRemotesText"
                :autosize="{ minRows: 2, maxRows: 4 }"
                placeholder="一行一个 URL，按优先级排序"
              />
            </label>
            <label class="form-field">
              <span>
                NPM 正式版上游
                <t-button size="small" variant="text" @click="resetNpmRemotes">恢复默认</t-button>
              </span>
              <t-textarea
                v-model="settingsDraft.npmRemotesText"
                :autosize="{ minRows: 2, maxRows: 4 }"
                placeholder="留空使用 npmmirror + npmjs；一行一个 URL"
              />
            </label>
          </div>

          <hr class="form-divider" />
          <header class="config-card__head config-card__head--section">
            <div>
              <h3>Blob 与清理</h3>
              <p>整 Project 共用；按日清理。</p>
            </div>
          </header>
          <div class="form-grid form-grid--base">
            <label class="form-field">
              <span>Blob 上传上限</span>
              <t-input v-model="settingsDraft.blobMaxSize" placeholder="100M" />
              <small v-if="doc.project.keySet">
                bucket <code>{{ doc.project.qualifiedName }}</code>，key 取自 Project。
              </small>
              <small v-else class="danger-text">Project 缺少 key，不生成 Blob。</small>
            </label>
            <label class="form-field">
              <span>清理时间</span>
              <t-input v-model="settingsDraft.pruneAt" placeholder="03:30" />
            </label>
            <label class="form-field">
              <span>Maven SNAPSHOT 保留</span>
              <t-input v-model.number="settingsDraft.mavenSnapshotKeep" type="number" :min="1" />
            </label>
            <label class="form-field">
              <span>NPM 开发版保留</span>
              <t-input v-model.number="settingsDraft.npmDevKeep" type="number" :min="1" />
            </label>
          </div>
        </section>
      </main>
      <t-empty v-else-if="!loading" description="未找到 Project" />
    </t-loading>
  </section>
</template>

<script setup lang="ts">
import { DialogPlugin, MessagePlugin } from 'tdesign-vue-next'
import { reactive, ref, computed } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import {
  getMicdnProject,
  saveMicdnSettings,
  type MicdnProjectDocument,
  type MicdnRepoCapability,
  type MicdnSettings,
} from '@/api/micdn'

/** 项目级设置的编辑态：列表用多行文本，密钥单独放，回存时按「留空保留」处理。 */
interface SettingsDraft {
  capabilities: Record<MicdnRepoCapability, boolean>
  devRoot: string
  mavenRemotesText: string
  npmRemotesText: string
  authMaxSize: string
  publishKeySet: boolean
  downloadKeySet: boolean
  blobMaxSize: string
  pruneAt: string
  mavenSnapshotKeep: number
  npmDevKeep: number
}

const repoCapabilityItems: Array<{ value: MicdnRepoCapability; label: string; hint: string }> = [
  { value: 'maven', label: 'Maven', hint: '仓库与 SNAPSHOT' },
  { value: 'npm', label: 'NPM', hint: '仓库与开发版' },
  { value: 'native', label: 'Native', hint: '依赖包缓存' },
]

const defaultMavenRemotes = [
  'https://repo1.maven.org/maven2',
  'https://maven.aliyun.com/nexus/content/groups/public',
]
const defaultNpmRemotes = [
  'https://registry.npmmirror.com',
  'https://registry.npmjs.org',
]

const route = useRoute()
const router = useRouter()
const projectId = String(route.params.id || '')

const doc = ref<MicdnProjectDocument>()
const loading = ref(false)
const saving = ref(false)
const settingsDraft = ref<SettingsDraft>()
const keys = reactive({ publishKey: '', downloadKey: '', clearPublish: false, clearDownload: false })

const projectTitle = computed(() => doc.value?.project.qualifiedName || doc.value?.project.name || 'Micdn 配置')

function applySettings(settings: MicdnSettings) {
  settingsDraft.value = {
    capabilities: {
      maven: settings.capabilities?.maven !== false,
      npm: settings.capabilities?.npm !== false,
      native: settings.capabilities?.native !== false,
    },
    devRoot: settings.devRoot || '',
    mavenRemotesText: (settings.maven?.remotes || []).join('\n'),
    npmRemotesText: (settings.npm?.remotes || []).join('\n'),
    authMaxSize: settings.auth?.maxSize || '64M',
    publishKeySet: settings.auth?.publishKeySet === true,
    downloadKeySet: settings.auth?.downloadKeySet === true,
    blobMaxSize: settings.blob?.maxSize || '100M',
    pruneAt: settings.prune?.at || '03:30',
    mavenSnapshotKeep: settings.prune?.mavenSnapshotKeep ?? 1,
    npmDevKeep: settings.prune?.npmDevKeep ?? 1,
  }
  keys.publishKey = ''
  keys.downloadKey = ''
  keys.clearPublish = false
  keys.clearDownload = false
}

async function load() {
  loading.value = true
  try {
    const project = await getMicdnProject(projectId)
    doc.value = project
    applySettings(project.settings)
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

function outgoingSettings(): MicdnSettings {
  const draft = settingsDraft.value
  if (!draft) throw new Error('没有加载项目设置')
  const auth: MicdnSettings['auth'] = { maxSize: draft.authMaxSize }
  if (keys.clearPublish) auth.publishKey = ''
  else if (keys.publishKey.length > 0) auth.publishKey = keys.publishKey
  if (keys.clearDownload) auth.downloadKey = ''
  else if (keys.downloadKey.length > 0) auth.downloadKey = keys.downloadKey
  return {
    capabilities: { ...draft.capabilities },
    devRoot: draft.devRoot.trim(),
    maven: { remotes: lines(draft.mavenRemotesText) },
    npm: { remotes: lines(draft.npmRemotesText) },
    auth,
    blob: { maxSize: draft.blobMaxSize },
    prune: {
      at: draft.pruneAt.trim() || '03:30',
      npmDevKeep: Math.max(1, Number(draft.npmDevKeep) || 1),
      mavenSnapshotKeep: Math.max(1, Number(draft.mavenSnapshotKeep) || 1),
    },
  }
}

async function saveSettings() {
  saving.value = true
  try {
    const payload = await saveMicdnSettings(projectId, outgoingSettings())
    doc.value = payload
    applySettings(payload.settings)
    MessagePlugin.success('Micdn 配置已保存')
  } catch (error) {
    MessagePlugin.error(error instanceof Error ? error.message : '保存 Micdn 配置失败')
  } finally {
    saving.value = false
  }
}

function openDeploy() {
  void router.push(`/micdn/projects/${projectId}/deploy`)
}

function resetMavenRemotes() {
  if (!settingsDraft.value) return
  settingsDraft.value.mavenRemotesText = defaultMavenRemotes.join('\n')
  MessagePlugin.success('已填入 Maven 默认上游')
}

function resetNpmRemotes() {
  if (!settingsDraft.value) return
  settingsDraft.value.npmRemotesText = defaultNpmRemotes.join('\n')
  MessagePlugin.success('已填入 NPM 默认上游')
}

function randomDownloadSuffix(): string {
  const bytes = new Uint8Array(8)
  crypto.getRandomValues(bytes)
  return Array.from(bytes, (value) => value.toString(16).padStart(2, '0')).join('')
}

function applyGeneratedDownloadKey() {
  const qualifiedName = doc.value?.project.qualifiedName || doc.value?.project.name || projectId
  keys.downloadKey = `${qualifiedName}.${randomDownloadSuffix()}`
  keys.clearDownload = false
  MessagePlugin.success('已生成下载密钥；保存后生效')
}

function generateDownloadKey() {
  if (!settingsDraft.value?.downloadKeySet || keys.clearDownload) {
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

void load()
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

.config-card {
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
}

.config-card__head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16px;
  padding: 12px 16px;
  border-bottom: 1px solid var(--td-component-stroke);
}

.config-card__head > div {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 3px 8px;
  min-width: 0;
}

.config-card__head h3 {
  margin: 0;
  font-size: 14px;
  font-weight: 600;
}

.config-card__head p {
  margin: 0;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

.config-card__head code {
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

.danger-text {
  color: var(--td-error-color) !important;
}

.capability-grid {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 12px 16px;
  padding: 16px;
}

.capability-item {
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 13px;
}

.capability-item__label {
  font-weight: 500;
}

.capability-item small {
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}

@media (max-width: 860px) {
  .form-grid,
  .form-grid--base,
  .capability-grid {
    grid-template-columns: 1fr;
  }
}
</style>
