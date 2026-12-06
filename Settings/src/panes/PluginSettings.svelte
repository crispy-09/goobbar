<!-- A plugin's own settings, drawn from what it declared: switches as Switches, choices of two to three short
     options as Segmented, longer ones as Pickers, grouped by the plugin's sections. -->
<script>
  import { SettingsPane, SettingsGroup, SettingsRow, Switch, Segmented, Picker } from '@goobkit/ui'
  import { send } from '../bridge.svelte.js'
  let { plugin } = $props()

  const sections = $derived.by(() => {
    const out = []
    for (const st of plugin.settings) {
      const name = st.section ?? ''
      let sec = out.find((x) => x.name === name)
      if (!sec) out.push((sec = { name, items: [] }))
      sec.items.push(st)
    }
    return out
  })
  const opts = (st) => st.options.map((o) => ({ value: o.value, label: o.title }))
  const short = (st) => st.options.length <= 3 && st.options.every((o) => o.title.length <= 14)
  const set = (key, value) => send({ type: 'setting', id: plugin.id, key, value })
</script>

<SettingsPane title={plugin.name}>
  {#each sections as sec (sec.name)}
    <SettingsGroup title={sec.name}>
      {#each sec.items as st (st.key)}
        <SettingsRow title={st.title}>
          {#if st.kind === 'switch'}
            <Switch checked={plugin.values[st.key] === true} onchange={(on) => set(st.key, on)} />
          {:else if short(st)}
            <Segmented value={plugin.values[st.key]} options={opts(st)} onchange={(v) => set(st.key, v)} />
          {:else}
            <Picker value={plugin.values[st.key]} options={opts(st)} onchange={(v) => set(st.key, v)} />
          {/if}
        </SettingsRow>
      {/each}
    </SettingsGroup>
  {/each}
</SettingsPane>
