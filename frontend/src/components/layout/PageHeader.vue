<script setup lang="ts">
defineProps<{
  title: string;
  class?: string;
}>();
</script>
<template>
  <h1 class="sr-only">{{ title }}</h1>
  <div
    v-if="$slots.actions"
    class="flex flex-wrap items-center justify-end gap-2"
    :class="$props.class"
  >
    <slot name="actions" />
  </div>
</template>
