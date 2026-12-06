<script>
  import { SettingsPane, SettingsGroup, SettingsRow, Switch, Button } from '@goobkit/ui'
  import { host, send } from '../bridge.svelte.js'
  const s = $derived(host.s)
  const grantNames = { toast: 'Show messages', 'topic:media': 'Read what is playing', 'topic:media:command': 'Control playback',
                       takeover: 'Take the whole bar for a moment', ask: 'Ask you to type a reply', surface: 'Draw its own pictures' }
</script>

<SettingsPane title="Plugins">
  {#each s.plugins as p (p.id)}
    <SettingsGroup title={p.name}>
      <SettingsRow title="On" description={p.status}>
        {#if p.stopped}<Button size="sm" onclick={() => send({ type: 'startAgain', id: p.id })}>Start Again</Button>{/if}
        <Switch checked={p.on} onchange={(on) => send({ type: 'pluginOn', id: p.id, value: on })} />
      </SettingsRow>
      {#each p.grants as g (g.id)}
        <SettingsRow title={grantNames[g.id] ?? g.id}>
          <Switch checked={g.on} onchange={(on) => send({ type: 'grant', id: p.id, grant: g.id, value: on })} />
        </SettingsRow>
      {/each}
      {#if p.approved}
        <SettingsRow title="Approval" description="Allowed by you; revoking stops it until you allow it again.">
          <Button size="sm" variant="danger" onclick={() => send({ type: 'revoke', id: p.id })}>Revoke</Button>
        </SettingsRow>
      {/if}
    </SettingsGroup>
  {/each}

  {#if s.waiting.length || s.denied.length}
    <SettingsGroup title="Other plugins" footer="Plugins from other developers run only once you allow them.">
      {#each s.waiting as w (w.id)}
        <SettingsRow title={w.signer} description={w.replaces ? `Signed as ${w.id}; a different program was allowed under this name before` : `Signed as ${w.id}`}>
          <Button size="sm" onclick={() => send({ type: 'deny', id: w.id })}>Deny</Button>
          <Button size="sm" variant="primary" disabled={!w.canAllow} onclick={() => send({ type: 'approve', id: w.id })}>{w.replaces ? 'Allow Instead' : 'Allow'}</Button>
        </SettingsRow>
      {/each}
      {#each s.denied as d (d.id)}
        <SettingsRow title={d.id} description="Denied">
          <Button size="sm" onclick={() => send({ type: 'forget', id: d.id })}>Forget</Button>
          {#if d.canAllow}<Button size="sm" onclick={() => send({ type: 'approve', id: d.id })}>Allow</Button>{/if}
        </SettingsRow>
      {/each}
    </SettingsGroup>
  {/if}
</SettingsPane>
