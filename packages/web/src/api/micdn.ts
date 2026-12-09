import { apiClient } from './client'
import { apiPath } from './prefix'

export type MicdnComponentKind = 'static_bundle' | 'www_doc'
export type MicdnSourceKind = 'jar' | 'npm' | 'dir' | 'zip'
/** 仓库能力在项目级：三个通道共用上游与鉴权，关闭后整个 Project 都不下发。 */
export type MicdnRepoCapability = 'maven' | 'npm' | 'native'
export const micdnRepoCapabilities: MicdnRepoCapability[] = ['maven', 'npm', 'native']
/** 页面展示用的能力集合：仓库开关来自设置，static/www 来自组件绑定，Blob 来自 Project key。 */
export type MicdnCapability = MicdnRepoCapability | 'static' | 'www' | 'blob'

export interface MicdnSource {
  kind: MicdnSourceKind
  ref: string
  inner: string
}

export interface StaticBundleSpec {
  sources: MicdnSource[]
}

export interface WwwDocSpec {
  source: MicdnSource
  tryFile: string
  autoDeploy: boolean
  autoGzip: boolean
}

export type MicdnComponentSpec = StaticBundleSpec | WwwDocSpec

export interface CdnComponent {
  id: string
  kind: MicdnComponentKind
  name: string
  mountName: string
  remark: string
  spec: MicdnComponentSpec
}

export interface ComponentDeployment {
  projectId: string
  projectName: string
  projectTitle: string
  qualifiedName: string
  componentId: string
  logoUrl?: string
  version: string
  contextPath: string
}

export interface CdnComponentDetail {
  data: CdnComponent
  deployments: ComponentDeployment[]
}

export interface MicdnRepoConfig {
  remotes: string[]
}

export interface MicdnAuthConfig {
  maxSize: string
  publishKey?: string
  downloadKey?: string
  publishKeySet?: boolean
  downloadKeySet?: boolean
}

/** 节点级配置：只有本节点自己的监听地址；static/www 由绑定的组件决定。 */
export interface MicdnNodeConfig {
  listen: string
}

/** 项目级共享设置：一份 Project 一份，所有节点共用仓库能力、上游、鉴权、Blob 与清理策略。 */
export interface MicdnSettings {
  capabilities: Record<MicdnRepoCapability, boolean>
  /** 开发版上游根地址：maven SNAPSHOT、npm 开发版、native 中心上游分别是它加固定后缀。 */
  devRoot: string
  maven: MicdnRepoConfig
  npm: MicdnRepoConfig
  auth: MicdnAuthConfig
  blob: { maxSize: string }
  prune: { at: string; npmDevKeep: number; mavenSnapshotKeep: number }
}

export interface MicdnBinding {
  id?: string
  componentId: string
  kind: MicdnComponentKind
  name: string
  mountName: string
  spec: MicdnComponentSpec
}

export interface MicdnBindingInput {
  componentId: string
}

export interface MicdnProjectSummary {
  id: string
  name: string
  qualifiedName: string
  title: string
  ip: string
  keyMasked: string
  keySet: boolean
}

export interface MicdnEndpointSummary {
  id: string
  name: string
  domain: string
  ips: string
}

export interface MicdnConfigEntry {
  id: string
  hosts: string[]
  endpointIds: string[]
  endpoints: MicdnEndpointSummary[]
  config: MicdnNodeConfig
  bindings: MicdnBinding[]
  xml: string
}

export interface MicdnConfigInput {
  hosts: string[]
  endpointIds: string[]
  config: MicdnNodeConfig
  bindings: MicdnBindingInput[]
}

export interface MicdnProjectDocument {
  project: MicdnProjectSummary
  settings: MicdnSettings
  configs: MicdnConfigEntry[]
  components: CdnComponent[]
}

export interface CdnComponentInput {
  kind: MicdnComponentKind
  name: string
  mountName: string
  remark: string
  spec: MicdnComponentSpec
}

export function defaultMicdnConfig(): MicdnNodeConfig {
  return { listen: '0.0.0.0:8888' }
}

export function defaultMicdnSettings(): MicdnSettings {
  return {
    capabilities: { maven: true, npm: true, native: true },
    devRoot: '',
    maven: { remotes: [] },
    npm: { remotes: [] },
    auth: { maxSize: '64M' },
    blob: { maxSize: '100M' },
    prune: { at: '03:30', npmDevKeep: 1, mavenSnapshotKeep: 1 },
  }
}

export function getMicdnProject(projectId: string): Promise<MicdnProjectDocument> {
  return apiClient.getPlain<MicdnProjectDocument>(apiPath('micdn', `/projects/${encodeURIComponent(projectId)}`))
}

export async function createMicdnConfig(projectId: string): Promise<MicdnProjectDocument> {
  return apiClient.post<unknown>(
    apiPath('micdn', `/projects/${encodeURIComponent(projectId)}/configs`),
    { config: defaultMicdnConfig() },
  ) as unknown as Promise<MicdnProjectDocument>
}

export async function saveMicdnSettings(
  projectId: string,
  settings: MicdnSettings,
): Promise<MicdnProjectDocument> {
  return apiClient.patch<unknown>(
    apiPath('micdn', `/projects/${encodeURIComponent(projectId)}/settings`),
    { config: settings },
  ) as unknown as Promise<MicdnProjectDocument>
}

export async function saveMicdnConfig(
  projectId: string,
  configId: string,
  input: MicdnConfigInput,
): Promise<MicdnProjectDocument> {
  return apiClient.patch<unknown>(
    apiPath('micdn', `/projects/${encodeURIComponent(projectId)}/configs/${encodeURIComponent(configId)}`),
    input,
  ) as unknown as Promise<MicdnProjectDocument>
}

export async function deleteMicdnConfig(projectId: string, configId: string): Promise<void> {
  await apiClient.delete(
    apiPath('micdn', `/projects/${encodeURIComponent(projectId)}/configs/${encodeURIComponent(configId)}`),
  )
}

export async function listCdnComponents(): Promise<CdnComponent[]> {
  const document = await apiClient.getPlain<{ data: CdnComponent[] }>(apiPath('micdn', '/components'))
  return document.data || []
}

export function getCdnComponent(id: string): Promise<CdnComponentDetail> {
  return apiClient.getPlain<CdnComponentDetail>(apiPath('micdn', `/components/${encodeURIComponent(id)}`))
}

export async function createCdnComponent(input: CdnComponentInput): Promise<CdnComponent> {
  const document = await apiClient.post<CdnComponent>(apiPath('micdn', '/components'), input)
  if (!document.data) throw new Error('创建组件后未返回数据')
  return document.data
}

export async function updateCdnComponent(id: string, input: CdnComponentInput): Promise<CdnComponent> {
  const document = await apiClient.patch<CdnComponent>(apiPath('micdn', `/components/${id}`), input)
  if (!document.data) throw new Error('更新组件后未返回数据')
  return document.data
}

export async function deleteCdnComponent(id: string): Promise<void> {
  await apiClient.delete(apiPath('micdn', `/components/${id}`))
}

export interface MicdnReloadResult {
  host: string
  ok: boolean
  error?: string
  data?: unknown
}

export async function reloadMicdnHost(projectId: string, host: string): Promise<MicdnReloadResult[]> {
  const document = (await apiClient.post(
    apiPath('micdn', `/projects/${encodeURIComponent(projectId)}/hosts/${encodeURIComponent(host)}/reload`),
    {},
  )) as { data?: MicdnReloadResult[] }
  return document.data || []
}

export async function reloadMicdnProject(projectId: string): Promise<MicdnReloadResult[]> {
  const document = (await apiClient.post(
    apiPath('micdn', `/projects/${encodeURIComponent(projectId)}/reload`),
    {},
  )) as { data?: MicdnReloadResult[] }
  return document.data || []
}

export async function reloadMicdnConfig(projectId: string, configId: string): Promise<MicdnReloadResult[]> {
  const document = (await apiClient.post(
    apiPath('micdn',
      `/projects/${encodeURIComponent(projectId)}/configs/${encodeURIComponent(configId)}/reload`),
    {},
  )) as { data?: MicdnReloadResult[] }
  return document.data || []
}

export function micdnXmlUrl(projectId: string, configId: string): string {
  return apiClient.resolveUrl(apiPath('micdn',
    `/projects/${encodeURIComponent(projectId)}/configs/${encodeURIComponent(configId)}/micdn.xml`))
}
