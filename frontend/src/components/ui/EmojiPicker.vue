<script lang="ts">
import { translate } from "@/services/i18n";
export const emojiGroups = [
  {
    key: "common",
    label: translate("常用"),
    emojis: [
      "🌐",
      "🤖",
      "🎬",
      "📺",
      "🎮",
      "💬",
      "🛡️",
      "🚫",
      "🇨🇳",
      "✈️",
      "⚡",
      "🚀",
      "✨",
      "🔎",
      "🧠",
      "☁️",
      "🔗",
      "📡",
      "🛰️",
      "🛜",
      "🧭",
      "🔒",
      "🔑",
      "📍",
      "🎯",
      "🌍",
      "🧩",
      "🛠️",
    ],
  },
  {
    key: "network",
    label: translate("网络"),
    emojis: [
      "🌐",
      "🛜",
      "📡",
      "🛰️",
      "☁️",
      "🔗",
      "🧭",
      "🧬",
      "🧠",
      "🤖",
      "💬",
      "📨",
      "📧",
      "🔎",
      "💻",
      "📱",
      "🖥️",
      "⌨️",
      "🖱️",
      "🧰",
      "🧪",
      "📦",
      "📁",
      "🗂️",
      "📶",
      "🔌",
      "🕸️",
      "🗺️",
      "💾",
      "💿",
      "🔋",
      "🪫",
      "📲",
      "☎️",
      "🖨️",
      "💡",
      "🔧",
      "🔩",
      "🛠️",
      "🧑‍💻",
      "👾",
    ],
  },
  {
    key: "media",
    label: translate("娱乐"),
    emojis: [
      "🎬",
      "📺",
      "🎵",
      "🎧",
      "🎤",
      "🎮",
      "🕹️",
      "📹",
      "📷",
      "🎞️",
      "🎥",
      "🍿",
      "🎭",
      "🎨",
      "📚",
      "📰",
      "🏀",
      "⚽",
      "🏈",
      "🎾",
      "🎲",
      "🧩",
      "🎸",
      "🎹",
      "🥁",
      "🎻",
      "🎷",
      "🎺",
      "📻",
      "🎙️",
      "🎼",
      "🎟️",
      "🎫",
      "🎪",
      "🖼️",
      "🎁",
      "🏆",
      "🥇",
      "🏅",
      "🏓",
      "🏸",
      "🏐",
      "⚾",
      "🥊",
      "⛳",
      "🎳",
      "🛹",
      "🎿",
      "🏂",
      "🪁",
    ],
  },
  {
    key: "security",
    label: translate("安全"),
    emojis: [
      "🛡️",
      "🚫",
      "🔒",
      "🔓",
      "🔐",
      "🔑",
      "🧱",
      "⚠️",
      "✅",
      "❌",
      "⛔",
      "🧯",
      "🚨",
      "👁️",
      "🕵️",
      "🧹",
      "🗑️",
      "📛",
      "🔞",
      "☢️",
      "☣️",
      "🧿",
      "⚔️",
      "🗝️",
      "🔏",
      "📜",
      "🧾",
      "📝",
      "🛑",
      "🚧",
      "🆘",
      "‼️",
      "❗",
      "❓",
      "👮",
      "🦺",
      "🩹",
      "💊",
      "🏥",
    ],
  },
  {
    key: "region",
    label: translate("地区"),
    emojis: [
      "🇨🇳",
      "🇭🇰",
      "🇲🇴",
      "🇹🇼",
      "🇯🇵",
      "🇰🇷",
      "🇸🇬",
      "🇺🇸",
      "🇬🇧",
      "🇩🇪",
      "🇫🇷",
      "🇳🇱",
      "🇨🇦",
      "🇦🇺",
      "🇮🇳",
      "🇷🇺",
      "🇧🇷",
      "🇪🇺",
      "🇹🇭",
      "🇻🇳",
      "🇲🇾",
      "🇵🇭",
      "🇮🇩",
      "🇹🇷",
      "🇵🇱",
      "🇮🇹",
      "🇪🇸",
      "🇵🇹",
      "🇨🇭",
      "🇸🇪",
      "🇳🇴",
      "🇫🇮",
      "🇩🇰",
      "🇳🇿",
      "🇲🇽",
      "🇦🇷",
      "🇨🇱",
      "🇵🇪",
      "🇨🇴",
      "🇪🇬",
      "🇿🇦",
      "🇦🇪",
      "🇮🇱",
    ],
  },
  {
    key: "symbol",
    label: translate("符号"),
    emojis: [
      "⭐",
      "🌟",
      "✨",
      "🔥",
      "⚡",
      "💎",
      "🎯",
      "📌",
      "📍",
      "🔴",
      "🟠",
      "🟡",
      "🟢",
      "🔵",
      "🟣",
      "⚫",
      "⚪",
      "🟤",
      "🔺",
      "🔻",
      "🔸",
      "🔹",
      "🔶",
      "🔷",
      "⬆️",
      "⬇️",
      "⬅️",
      "➡️",
      "↗️",
      "↘️",
      "↙️",
      "↖️",
      "🔺",
      "🔻",
      "💠",
      "🔘",
      "⭕",
      "❌",
      "✔️",
      "➕",
      "➖",
      "✖️",
      "➗",
      "♻️",
      "♾️",
      "©️",
      "®️",
      "™️",
    ],
  },
  {
    key: "more",
    label: translate("更多"),
    emojis: [
      "😀",
      "😄",
      "😁",
      "😎",
      "🤔",
      "😺",
      "🐶",
      "🐱",
      "🦊",
      "🐼",
      "🐳",
      "🦄",
      "🌈",
      "☀️",
      "🌙",
      "⭐",
      "🌍",
      "🏠",
      "🏢",
      "🚗",
      "🚄",
      "✈️",
      "🚢",
      "⏱️",
      "📅",
      "💰",
      "💡",
      "🔧",
      "🧲",
      "🪄",
      "😊",
      "😂",
      "🤣",
      "😍",
      "🤩",
      "🥳",
      "😴",
      "😇",
      "🤝",
      "👍",
      "👎",
      "👏",
      "🙏",
      "💪",
      "👀",
      "🫡",
      "🐭",
      "🐹",
      "🐰",
      "🐻",
      "🐨",
      "🐯",
      "🦁",
      "🐸",
      "🐵",
      "🦉",
      "🦋",
      "🐝",
      "🌸",
      "🌺",
      "🌻",
      "🌲",
      "🍀",
      "🍎",
      "🍔",
      "🍕",
      "🍜",
      "☕",
      "🍺",
      "🎉",
      "🎊",
      "🛒",
      "🎒",
      "🧳",
      "📬",
      "📮",
      "⏰",
      "🔔",
      "💬",
      "❤️",
      "💔",
      "💯",
    ],
  },
] as const;

export const defaultEmojis = emojiGroups
  .flatMap((group) => [...group.emojis])
  .filter((emoji, index, items) => items.indexOf(emoji) === index);
</script>

<script setup lang="ts">
import { computed, ref } from "vue";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import { getFlagImageURL } from "@/utils/nodeFlags";

const props = withDefaults(
  defineProps<{ value: string; emojis?: string[]; disabled?: boolean }>(),
  { emojis: () => defaultEmojis },
);

const emit = defineEmits<{ change: [string]; "update:value": [string] }>();
const useNativeEmoji = hasNativeMobileShell();
const open = ref(false);
const query = ref("");
const custom = ref("");
type EmojiGroupKey = (typeof emojiGroups)[number]["key"];
const activeGroup = ref<EmojiGroupKey>(emojiGroups[0].key);

const visible = computed(() => {
  if (query.value.trim())
    return props.emojis.filter((emoji) => emoji.includes(query.value.trim()));
  return (
    emojiGroups.find((group) => group.key === activeGroup.value)?.emojis ??
    props.emojis
  );
});

const isFlag = (emoji: string) => /^\p{Regional_Indicator}{2}$/u.test(emoji);

function select(value: string) {
  emit("change", value);
  emit("update:value", value);
  open.value = false;
}

function selectGroup(key: EmojiGroupKey) {
  activeGroup.value = key;
  query.value = "";
}

function apply() {
  const value = custom.value.trim();
  if (!value) return;
  select(value);
  custom.value = "";
}
</script>

<template>
  <div class="relative">
    <button
      type="button"
      :disabled="disabled"
      class="flex h-[34px] w-12 items-center justify-center rounded-md border border-[var(--border-default)] bg-[var(--button-secondary-bg)] text-sm transition-colors hover:border-[var(--button-primary-border)] hover:bg-[var(--button-secondary-hover)]"
      :title="translate('选择 emoji')"
      @click="open = !open"
    >
      <img
        v-if="value && !useNativeEmoji && isFlag(value)"
        :src="getFlagImageURL(value)"
        :alt="value"
        class="h-5 w-5 object-contain"
      />
      <span v-else>{{ value || translate("无") }}</span>
    </button>

    <div
      v-if="open"
      class="absolute left-0 top-10 z-20 w-[min(460px,calc(100vw-2rem))] rounded-xl border border-[var(--border-default)] bg-[var(--bg-elevated)] p-4 shadow-[var(--shadow-card)]"
    >
      <div class="mb-2 flex items-center justify-between gap-2">
        <span class="text-xs font-medium text-[var(--text-primary)]">{{
          translate("选择 emoji")
        }}</span>
        <button
          type="button"
          class="aw-action-button aw-action-neutral !h-7"
          @click="select('')"
        >
          {{ translate("清除") }}
        </button>
      </div>

      <input
        v-model="query"
        :placeholder="translate('搜索或粘贴 emoji')"
        class="mb-2 h-8 w-full"
      />

      <div class="mb-2 flex gap-1 overflow-x-auto pb-1">
        <button
          v-for="group in emojiGroups"
          :key="group.key"
          type="button"
          class="shrink-0 rounded-md border px-2 py-1 text-xs transition-colors"
          :class="
            activeGroup === group.key && !query
              ? 'border-[var(--button-primary-border)] bg-[var(--button-primary-bg)] text-[var(--button-primary-text)]'
              : 'border-[var(--border-default)] bg-[var(--button-secondary-bg)] text-[var(--text-secondary)] hover:bg-[var(--button-secondary-hover)]'
          "
          @click="selectGroup(group.key)"
        >
          {{ group.label }}
        </button>
      </div>

      <div class="grid max-h-64 grid-cols-8 gap-2 overflow-auto pr-1">
        <button
          v-for="emoji in visible"
          :key="emoji"
          type="button"
          class="flex h-10 items-center justify-center rounded-md bg-[var(--button-secondary-bg)] text-xl transition-colors hover:bg-[var(--button-secondary-hover)]"
          :class="value === emoji ? 'ring-1 ring-[var(--color-primary)]' : ''"
          :title="emoji"
          @click="select(emoji)"
        >
          <img
            v-if="!useNativeEmoji && isFlag(emoji)"
            :src="getFlagImageURL(emoji)"
            :alt="emoji"
            class="h-5 w-5 object-contain"
            loading="lazy"
          />
          <span v-else>{{ emoji }}</span>
        </button>
        <div
          v-if="!visible.length"
          class="col-span-8 py-5 text-center text-xs text-[var(--text-tertiary)]"
        >
          {{ translate("没有匹配的 emoji，可在下方自定义输入") }}
        </div>
      </div>

      <div class="mt-3 grid grid-cols-[minmax(0,1fr)_auto] gap-2">
        <input
          v-model="custom"
          :placeholder="translate('自定义 emoji')"
          class="h-8"
          @keydown.enter="apply"
        />
        <button
          type="button"
          class="aw-action-button aw-action-success !h-8"
          @click="apply"
        >
          {{ translate("使用") }}
        </button>
      </div>
    </div>
  </div>
</template>
