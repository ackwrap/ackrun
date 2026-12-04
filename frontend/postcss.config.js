import tailwindcss from '@tailwindcss/postcss'

const scopeAckTier = {
  postcssPlugin: 'scope-acktier-workbench',
  Once(root) {
    root.walkRules((rule) => {
      const file = rule.source?.input.file?.replaceAll('\\', '/') ?? ''
      if (!/\/acktier\/web\/shared\/(?:cockpit|topbar)\.css$/.test(file)) return
      if (rule.parent.type === 'atrule' && rule.parent.name.endsWith('keyframes')) return
      rule.selectors = rule.selectors.map((selector) =>
        selector === ':host'
          ? '.acktier-workbench'
          : `:where(.acktier-workbench) ${selector}`,
      )
    })
  },
}

export default {
  plugins: [scopeAckTier, tailwindcss()],
}
