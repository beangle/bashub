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

/** Wujie 壳层由门户提供 AppShell，这里只负责把门户主题落到子应用文档。 */
function applyWujieTheme(value: PortalThemeMode) {
  document.documentElement.setAttribute('theme-mode', value)
  document.documentElement.style.colorScheme = value
}

let unbindPortalUi: (() => void) | undefined

onMounted(() => {
  if (!isWujie) return
  applyWujieTheme(detectPortalThemeMode())
  unbindPortalUi = bindPortalUiSync({ onThemeMode: applyWujieTheme })
})

onBeforeUnmount(() => unbindPortalUi?.())
</script>
