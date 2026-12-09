import { createRouter, createWebHistory } from 'vue-router'
import { resourceApiPath } from '@/api/prefix'
import { resourceSchemas, resourceTabGroups } from '@/resources'

const tabSchemaKeys = new Set(resourceTabGroups.flatMap((group) => group.tabs.map((tab) => tab.key)))

// 服务只在群集编辑抽屉内维护，不再提供独立资源页；保留 schema 供关联和表单字段复用。
const embeddedOnly = new Set(['servers'])
const resourceRoutes = resourceSchemas
  .filter((schema) => !embeddedOnly.has(schema.key) && !tabSchemaKeys.has(schema.key))
  .map((schema) => ({
    path: resourceApiPath(schema.path),
    component: () => import('@/views/ResourceListView.vue'),
    props: { schemaKey: schema.key },
    meta: { title: schema.title },
  }))

const tabRoutes = resourceTabGroups.map((group) => ({
  path: group.path,
  component: () => import('@/views/ResourceTabsView.vue'),
  props: { groupKey: group.key },
  meta: { title: group.title },
}))

/** 平台功能详情页（脚本就地维护，卡片墙由 `schema.cardLink` 指过来）。 */
const detailRoutes = [
  {
    path: '/config/platform-features/:id',
    component: () => import('@/views/PlatformFeatureDetailView.vue'),
    meta: { title: '平台功能' },
  },
  {
    path: '/config/artifacts/:id',
    component: () => import('@/views/ArtifactDetailView.vue'),
    meta: { title: '组件详情' },
  },
  {
    path: '/config/hosts/:id',
    component: () => import('@/views/HostDetailView.vue'),
    meta: { title: '主机详情' },
  },
  {
    path: '/config/forms/:schemaKey/new',
    component: () => import('@/views/ResourceFormView.vue'),
    meta: { title: '新建' },
  },
  {
    path: '/config/forms/:schemaKey/:id/edit',
    component: () => import('@/views/ResourceFormView.vue'),
    meta: { title: '编辑' },
  },
  {
    path: '/config/projects/:id/external-routes',
    component: () => import('@/views/ExternalRoutesView.vue'),
    meta: { title: '外部路由' },
  },
  {
    path: '/config/projects/:id',
    component: () => import('@/views/ProjectDetailView.vue'),
    meta: { title: '配置详情' },
  },
  // 旧地址默认进部署页；项目级设置在 /config。
  { path: '/micdn/projects/:id', redirect: (to: { params: Record<string, string | string[]> }) => `/micdn/projects/${to.params.id}/deploy` },
  {
    path: '/micdn/projects/:id/config',
    component: () => import('@/views/MicdnConfigView.vue'),
    meta: { title: 'Micdn 配置' },
  },
  {
    path: '/micdn/projects/:id/deploy',
    component: () => import('@/views/MicdnDeployView.vue'),
    meta: { title: 'Micdn 部署' },
  },
  {
    path: '/micdn/components',
    component: () => import('@/views/CdnComponentsView.vue'),
    meta: { title: 'Micdn 组件目录' },
  },
  {
    path: '/micdn/components/:id',
    component: () => import('@/views/CdnComponentDetailView.vue'),
    meta: { title: 'Micdn 组件详情' },
  },
]

const router = createRouter({
  history: createWebHistory(import.meta.env.VITE_APP_BASE || import.meta.env.BASE_URL),
  routes: [
    { path: '/', redirect: '/home' },
    { path: '/home', component: () => import('@/views/HomeView.vue'), meta: { title: '概览' } },
    ...resourceRoutes,
    ...tabRoutes,
    ...detailRoutes,
    { path: '/monitor/agents', component: () => import('@/views/AgentView.vue'), meta: { title: '在线节点' } },
    { path: '/monitor/overview', component: () => import('@/views/ProjectOverviewView.vue'), meta: { title: '项目总览' } },
    {
      path: '/monitor/agents/:project/events',
      component: () => import('@/views/AgentEventsView.vue'),
      meta: { title: '启停记录' },
    },
    {
      path: '/monitor/agents/:project/history',
      component: () => import('@/views/AgentHistoryView.vue'),
      meta: { title: '运行历史' },
    },
    {
      path: '/monitor/agents/:project/servers/:instance',
      component: () => import('@/views/AgentServerView.vue'),
      meta: { title: 'Server 详情' },
    },
  ],
})

export default router
