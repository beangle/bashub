/**
 * 手机端主题状态：与 PC/门户共用 `beangle.ui.theme-mode`，并直接控制
 * `<html theme-mode>`，TDesign Mobile 的深色变量因此生效。
 */
import { ref } from 'vue'
import { detectPortalThemeMode, UI_STORAGE_KEYS, type PortalThemeMode } from '@beangle/ems-app'

const themeMode = ref<PortalThemeMode>(detectPortalThemeMode())

function applyThemeMode(value: PortalThemeMode): void {
  themeMode.value = value
  document.documentElement.setAttribute('theme-mode', value)
  document.documentElement.style.colorScheme = value
  try {
    localStorage.setItem(UI_STORAGE_KEYS.themeMode, value)
  } catch {
    // 无存储权限时仍应用当前会话的主题。
  }
  const themeColor = document.querySelector('meta[name="theme-color"]')
  if (themeColor) themeColor.setAttribute('content', value === 'dark' ? '#1a1a1a' : '#0052d9')
}

export function useThemeMode() {
  return { themeMode, applyThemeMode }
}
