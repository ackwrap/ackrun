<script setup lang="ts">
import ApiTokenModal from "@/components/ApiTokenModal.vue";
import { displayLanguage } from "@/services/i18n";
</script>

<template>
  <RouterView :key="displayLanguage" />
  <ApiTokenModal />
</template>
