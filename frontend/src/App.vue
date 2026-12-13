<script setup lang="ts">
import ApiTokenModal from "@/components/ApiTokenModal.vue";
import { MobileSelectPicker } from "@/components/ui/mobilePickers";
import { displayLanguage } from "@/services/i18n";
</script>

<template>
  <RouterView :key="displayLanguage" />
  <ApiTokenModal />
  <MobileSelectPicker v-if="MobileSelectPicker" />
</template>
