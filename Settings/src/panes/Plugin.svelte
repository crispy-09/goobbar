<!-- One plugin's page: whether it runs, who signed it, its own settings (drawn from what it declared: switches as
     Switches, two or three short choices as Segmented, longer ones as Pickers, grouped by its sections), what it may
     do, its place on the bar, and for an installed one Remove. -->
<script>
  import { SettingsGroup, SettingsRow, Switch, Segmented, Picker, Button, IconButton, Dialog } from '@goobkit/ui'
  import ChevronLeft from '@lucide/svelte/icons/chevron-left'
  import ArrowLeft from '@lucide/svelte/icons/arrow-left'
  import ArrowRight from '@lucide/svelte/icons/arrow-right'
  import Pane from '../lib/Pane.svelte'
  import { send } from '../bridge.svelte.js'
  import { nav } from '../lib/nav.svelte.js'
  let { plugin: p } = $props()

  const grantNames = { toast: 'Show messages', 'topic:media': 'Read what is playing', 'topic:media:command': 'Control playback',
                       takeover: 'Take the whole bar for a moment', ask: 'Ask you to type a reply', surface: 'Draw its own pictures' }
  const sections = $derived.by(() => {
    const out = []
    for (const st of p.settings) {
      const name = st.section ?? ''
      let sec = out.find((x) => x.name === name)
      if (!sec) out.push((sec = { name, items: [] }))
      sec.items.push(st)
    }
    return out
  })
  const opts = (st) => st.options.map((o) => ({ value: o.value, label: o.title }))
  const short = (st) => st.options.length <= 3 && st.options.every((o) => o.title.length <= 14)
  const set = (key, value) => send({ type: 'setting', id: p.id, key, value })
  const msg = (type, extra = {}) => () => send({ type, id: p.id, ...extra })
  const allowed = $derived(p.state !== 'waiting' && p.state !== 'denied')
  const ordinal = (n) => ['First', 'Second', 'Third', 'Fourth', 'Fifth', 'Sixth'][n] ?? `Number ${n + 1}`
  let confirming = $state(false)
</script>

<Pane title={p.name}>
  {#snippet back()}
    <Button variant="plain" size="sm" icon={ChevronLeft} onclick={() => (nav.page = 'plugins')}>Plugins</Button>
  {/snippet}

  <SettingsGroup>
    {#if p.state === 'waiting'}
      <SettingsRow title="Waiting to be allowed" description={p.replaces ? 'A different program was allowed under this name before.' : 'It runs once you allow it.'}>
        <Button size="sm" onclick={msg('deny')}>Deny</Button>
        <Button size="sm" variant="primary" disabled={!p.canAllow} onclick={msg('approve')}>{p.replaces ? 'Allow Instead' : 'Allow'}</Button>
      </SettingsRow>
    {:else if p.state === 'denied'}
      <SettingsRow title="Denied" description="It can’t run until you allow it.">
        <Button size="sm" onclick={msg('forget')}>Forget</Button>
        {#if p.canAllow}<Button size="sm" onclick={msg('approve')}>Allow</Button>{/if}
      </SettingsRow>
    {:else}
      <SettingsRow title="On" description={p.status}>
        {#if p.state === 'stopped'}<Button size="sm" onclick={msg('startAgain')}>Start Again</Button>{/if}
        <Switch checked={p.on} onchange={(on) => send({ type: 'pluginOn', id: p.id, value: on })} />
      </SettingsRow>
    {/if}
    <SettingsRow title="Signed by" description={p.id}><span class="value">{p.signer}</span></SettingsRow>
    {#if p.ownName}
      <SettingsRow title="Calls itself" description="Its own name for itself, not checked by GoobBar"><span class="value">{p.ownName}</span></SettingsRow>
    {/if}
  </SettingsGroup>

  {#each sections as sec (sec.name)}
    <SettingsGroup title={sec.name}>
      {#each sec.items as st (st.key)}
        <SettingsRow title={st.title}>
          {#if st.kind === 'switch'}
            <Switch checked={p.values[st.key] === true} onchange={(on) => set(st.key, on)} />
          {:else if short(st)}
            <Segmented value={p.values[st.key]} options={opts(st)} onchange={(v) => set(st.key, v)} />
          {:else}
            <Picker value={p.values[st.key]} options={opts(st)} onchange={(v) => set(st.key, v)} />
          {/if}
        </SettingsRow>
      {/each}
    </SettingsGroup>
  {/each}

  {#if allowed}
    <SettingsGroup title="Permissions">
      {#each p.grants as g (g.id)}
        <SettingsRow title={grantNames[g.id] ?? g.id}>
          <Switch checked={g.on} onchange={(on) => send({ type: 'grant', id: p.id, grant: g.id, value: on })} />
        </SettingsRow>
      {/each}
    </SettingsGroup>
  {/if}

  {#if p.place}
    <SettingsGroup title="On the bar">
      <SettingsRow title="Position" description="{ordinal(p.place.index)} of {p.place.count}, from the left">
        <IconButton icon={ArrowLeft} label="Move left" variant="outlined" size="sm" disabled={p.place.index === 0} onclick={msg('move', { by: -1 })} />
        <IconButton icon={ArrowRight} label="Move right" variant="outlined" size="sm" disabled={p.place.index === p.place.count - 1} onclick={msg('move', { by: 1 })} />
      </SettingsRow>
    </SettingsGroup>
  {/if}

  {#if p.approved || p.removable}
    <SettingsGroup>
      {#if p.approved}
        <SettingsRow title="Approval" description="Revoking stops it until you allow it again.">
          <Button size="sm" onclick={msg('revoke')}>Revoke</Button>
        </SettingsRow>
      {/if}
      {#if p.removable}
        <SettingsRow title="Remove" description="Deletes it from GoobBar with its approval and settings.">
          <Button size="sm" variant="danger" onclick={() => (confirming = true)}>Remove…</Button>
        </SettingsRow>
      {/if}
    </SettingsGroup>
  {/if}
</Pane>

<Dialog bind:open={confirming} title="Remove {p.name}?">
  <p>Its copy in GoobBar’s Plugins folder, its approval and its settings are deleted.</p>
  {#snippet actions()}
    <Button onclick={() => (confirming = false)}>Cancel</Button>
    <Button variant="danger" onclick={() => { confirming = false; send({ type: 'removePlugin', id: p.id }); nav.page = 'plugins' }}>Remove</Button>
  {/snippet}
</Dialog>

<style>
  .value { color: var(--text-2); font-size: var(--text-md); max-width: 260px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
</style>
