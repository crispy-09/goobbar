<script>
  import { SettingsPane, SettingsGroup, SettingsRow, Switch, Notice } from '@goobkit/ui'
  import { host, send } from '../bridge.svelte.js'
  const s = $derived(host.s)
  const describe = (src) => src.problem ?? (!src.on ? 'Off' : src.connected ? 'Connected' : 'Connecting…')
</script>

<SettingsPane title="Music Sources">
  {#if s.folderProblem}<Notice tone="error">{s.folderProblem}</Notice>{/if}
  <SettingsGroup footer="Players that can show what they play on the Touch Bar. Which one the bar shows is chosen on the bar itself, and on the Now Playing plugin’s page.">
    {#each s.sources as src (src.id)}
      <SettingsRow title={src.name} description={describe(src)}>
        <Switch checked={src.on} onchange={(on) => send({ type: 'source', id: src.id, value: on })} />
      </SettingsRow>
    {:else}
      <SettingsRow title="None found" description="Open GoobMusic, or another Goob player, and it appears here." />
    {/each}
  </SettingsGroup>
</SettingsPane>
