<template>
  <div ref="root" class="node-picker">
    <button
      type="button"
      class="node-picker__trigger"
      :aria-expanded="open"
      aria-haspopup="listbox"
      @click="open = !open"
    >
      <span v-if="selected.length === 0" class="node-picker__placeholder">{{ placeholder }}</span>
      <span v-else class="node-picker__nodes">
        <span v-for="node in selected" :key="node.value" class="node-picker__node" :title="node.label">
          {{ node.value }}
        </span>
      </span>
      <ChevronDownIcon class="node-picker__chevron" :class="{ 'is-open': open }" />
    </button>
    <div v-if="open" class="node-picker__menu" role="listbox" aria-multiselectable="true">
      <button
        v-for="option in options"
        :key="option.value"
        type="button"
        class="node-picker__option"
        :class="{ 'is-selected': isSelected(option.value), 'is-disabled': option.disabled }"
        role="option"
        :aria-selected="isSelected(option.value)"
        :disabled="option.disabled"
        @click="toggle(option)"
      >
        <span class="node-picker__option-label">{{ option.label }}</span>
        <span v-if="option.disabled" class="node-picker__option-note">已被其他配置使用</span>
        <CheckIcon v-if="isSelected(option.value)" class="node-picker__check" />
      </button>
      <p v-if="options.length === 0" class="node-picker__empty">{{ emptyText }}</p>
    </div>
  </div>
</template>

<script setup lang="ts">
import { CheckIcon, ChevronDownIcon } from 'tdesign-icons-vue-next'
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'

export interface NodePickerOption {
  value: string
  label: string
  disabled?: boolean
}

const props = defineProps<{
  modelValue: string[]
  options: NodePickerOption[]
  placeholder?: string
  emptyText?: string
}>()
const emit = defineEmits<{ 'update:modelValue': [value: string[]] }>()

const open = ref(false)
const root = ref<HTMLElement>()

/** 选中的节点以 IP 展示（部署按 IP 生效），主机名放在 title 里。 */
const selected = computed(() =>
  props.modelValue.map((value) => ({
    value,
    label: props.options.find((option) => option.value === value)?.label ?? value,
  })),
)

function isSelected(value: string): boolean {
  return props.modelValue.includes(value)
}

function toggle(option: NodePickerOption) {
  if (option.disabled) return
  emit(
    'update:modelValue',
    isSelected(option.value)
      ? props.modelValue.filter((value) => value !== option.value)
      : [...props.modelValue, option.value],
  )
}

function onDocumentClick(event: MouseEvent) {
  if (!open.value) return
  const target = event.target
  if (target instanceof Node && root.value?.contains(target)) return
  open.value = false
}

function onDocumentKeydown(event: KeyboardEvent) {
  if (event.key === 'Escape') open.value = false
}

onMounted(() => {
  document.addEventListener('click', onDocumentClick)
  document.addEventListener('keydown', onDocumentKeydown)
})

onBeforeUnmount(() => {
  document.removeEventListener('click', onDocumentClick)
  document.removeEventListener('keydown', onDocumentKeydown)
})
</script>

<style scoped>
/* 节点选择沿用监控页项目标题处的下拉形态：当前值即触发器，不另起一个选择框。 */
.node-picker {
  position: relative;
  min-width: 0;
}

.node-picker__trigger {
  display: flex;
  width: 100%;
  min-height: 32px;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 4px 8px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
  color: var(--td-text-color-primary);
  font-size: 13px;
  text-align: left;
  cursor: pointer;
}

.node-picker__trigger:hover {
  border-color: var(--td-brand-color);
}

.node-picker__placeholder {
  color: var(--td-text-color-placeholder);
}

.node-picker__nodes {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
}

.node-picker__node {
  padding: 1px 6px;
  border-radius: 4px;
  background: var(--td-bg-color-container-hover);
  font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', monospace;
  font-size: 12px;
}

.node-picker__chevron {
  flex: none;
  font-size: 15px;
  color: var(--td-text-color-placeholder);
  transition: transform 0.15s ease;
}

.node-picker__chevron.is-open {
  transform: rotate(180deg);
}

.node-picker__menu {
  position: absolute;
  top: calc(100% + 4px);
  left: 0;
  z-index: 30;
  min-width: 100%;
  max-width: min(420px, calc(100vw - 48px));
  max-height: 280px;
  overflow: auto;
  padding: 4px;
  border: 1px solid var(--td-component-stroke);
  border-radius: 6px;
  background: var(--td-bg-color-container);
  box-shadow: 0 8px 24px rgb(0 0 0 / 14%);
}

.node-picker__option {
  display: flex;
  width: 100%;
  align-items: center;
  gap: 8px;
  padding: 7px 9px;
  border: 0;
  border-radius: 4px;
  background: transparent;
  color: var(--td-text-color-primary);
  font-size: 13px;
  text-align: left;
  cursor: pointer;
}

.node-picker__option:hover {
  background: var(--td-bg-color-container-hover);
}

.node-picker__option.is-selected {
  color: var(--td-brand-color);
  background: var(--td-brand-color-light);
}

.node-picker__option.is-disabled {
  color: var(--td-text-color-disabled);
  cursor: not-allowed;
}

.node-picker__option.is-disabled:hover {
  background: transparent;
}

.node-picker__option-label {
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.node-picker__option-note {
  flex: none;
  margin-left: auto;
  color: var(--td-text-color-placeholder);
  font-size: 11px;
}

.node-picker__check {
  flex: none;
  margin-left: auto;
  font-size: 15px;
}

.node-picker__empty {
  margin: 0;
  padding: 8px 9px;
  color: var(--td-text-color-placeholder);
  font-size: 12px;
}
</style>
