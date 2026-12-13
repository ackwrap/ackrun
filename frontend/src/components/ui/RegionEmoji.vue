<script setup lang="ts">
import { computed } from "vue";
import { flagPosition } from "@/utils/nodeFlags";
import atlas from "../../../../packages/ackwrap_ui/assets/flags/regions.png";

const props = defineProps<{ emoji: string }>();
const position = computed(() => flagPosition(props.emoji));
</script>

<template>
  <span
    v-if="position"
    role="img"
    :aria-label="emoji"
    class="inline-block shrink-0 bg-no-repeat align-[-0.125em]"
    :style="{
      backgroundImage: `url(${atlas})`,
      backgroundSize: '2600% 2600%',
      backgroundPosition: position,
    }"
  />
  <span
    v-else
    class="inline-flex shrink-0 items-center justify-center leading-none"
    >{{ emoji }}</span
  >
</template>
