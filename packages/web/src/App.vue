<template>
  <component :is="isWujie ? MicroShell : StandaloneShell" />
</template>

<script setup lang="ts">
import { onBeforeUnmount, onMounted } from 'vue'
import {
  bindPortalUiSync,
  detectPortalThemeMode,
  isWujieMicroApp,
  MicroShell,
  type PortalThemeMode,
} from '@beangle/ems-app'
import StandaloneShell from '@/components/StandaloneShell.vue'

const isWujie = isWujieMicroApp()

/** Wujie 的宿主文档；跨域时拿不到，返回 null。 */
function hostDocument(): Document | null {
  try {
    return window.parent && window.parent !== window ? window.parent.document : null
  } catch {
    return null
  }
}

/** EMS Shell 用 data-theme / data-bs-theme / theme-dark 表达深色，TDesign 用 theme-mode。 */
function themeFromDocument(doc: Document | null): PortalThemeMode | null {
  const html = doc?.documentElement
  if (!html) return null
  if (
    html.classList.contains('theme-dark') ||
    html.getAttribute('data-theme') === 'dark' ||
    html.getAttribute('data-bs-theme') === 'dark' ||
    html.getAttribute('theme-mode') === 'dark'
  )
    return 'dark'
  if (
    html.classList.contains('theme-light') ||
    html.getAttribute('data-theme') === 'light' ||
    html.getAttribute('data-bs-theme') === 'light' ||
    html.getAttribute('theme-mode') === 'light'
  )
    return 'light'
  return null
}

let appliedTheme: PortalThemeMode | undefined
let hostObserver: MutationObserver | undefined

/** 门户负责外壳配色；子应用把同一主题同时落到自己文档和宿主文档的 theme-mode。 */
function applyWujieTheme(value: PortalThemeMode) {
  if (appliedTheme === value) return
  appliedTheme = value
  // BUI/TDesign 只认 theme-mode；data-theme/data-bs-theme/theme-dark 是 EMS 宿主
  // 自己的约定，子应用只读取、不重复写入。
  const docs = [document, hostDocument()].filter((doc): doc is Document => !!doc)
  for (const doc of docs) {
    doc.documentElement.setAttribute('theme-mode', value)
    doc.documentElement.style.colorScheme = value
  }
}

let unbindPortalUi: (() => void) | undefined

onMounted(() => {
  if (!isWujie) return
  const detected = themeFromDocument(hostDocument()) ?? detectPortalThemeMode()
  applyWujieTheme(detected)
  unbindPortalUi = bindPortalUiSync({ onThemeMode: applyWujieTheme })

  const host = hostDocument()
  if (host && typeof MutationObserver !== 'undefined') {
    hostObserver = new MutationObserver(() => {
      const value = themeFromDocument(host)
      if (value) applyWujieTheme(value)
    })
    hostObserver.observe(host.documentElement, {
      attributes: true,
      attributeFilter: ['data-theme', 'data-bs-theme', 'class'],
    })
  }
})

onBeforeUnmount(() => {
  unbindPortalUi?.()
  hostObserver?.disconnect()
})
</script>
