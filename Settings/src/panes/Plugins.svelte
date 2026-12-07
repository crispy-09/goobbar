<!-- Every plugin GoobBar knows, in one list: a row each with its icon, name, who signed it and its status, a switch
     (Allow and Deny instead while it waits) and the way into its own page. "Add Plugin…" copies a .goobplugin into
     GoobBar's Plugins folder; so does dropping one on the window. -->
<script>
  import { SettingsGroup, Switch, Button, Notice } from '@goobkit/ui'
  import ChevronRight from '@lucide/svelte/icons/chevron-right'
  import Plus from '@lucide/svelte/icons/plus'
  import Pane from '../lib/Pane.svelte'
  import { host, send } from '../bridge.svelte.js'
  import { openPlugin } from '../lib/nav.svelte.js'
  import { pluginIcon } from '../lib/icons.js'
  const s = $derived(host.s)
  const stop = (e) => e.stopPropagation()
  const key = (id) => (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openPlugin(id) } }
</script>

<Pane title="Plugins">
  {#snippet actions()}
    <Button variant="primary" pill icon={Plus} onclick={() => send({ type: 'addPlugin' })}>Add Plugin…</Button>
  {/snippet}
  {#if s.added}
    <Notice tone={s.added.tone} ondismiss={s.added.tone === 'info' ? undefined : () => send({ type: 'dismissAdded' })}>{s.added.text}</Notice>
  {/if}
  <SettingsGroup footer="Plugins from other developers run only once you allow them. Drop a .goobplugin here to add it.">
    {#each s.plugins as p (p.id)}
      {@const Icon = pluginIcon(p)}
      <div class="row" role="button" tabindex="0" onclick={() => openPlugin(p.id)} onkeydown={key(p.id)} aria-label="{p.name}, {p.status}">
        <span class="icon"><Icon size={18} strokeWidth={2} aria-hidden="true" /></span>
        <div class="text">
          <span class="name">{p.name}</span>
          <span class="sub">{#if p.ownName}Calls itself “{p.ownName}” · {/if}{p.signer} · {p.status}</span>
        </div>
        <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions (the controls take the keys) -->
        <div class="control" onclick={stop}>
          {#if p.state === 'waiting'}
            <Button size="sm" onclick={() => send({ type: 'deny', id: p.id })}>Deny</Button>
            <Button size="sm" variant="primary" disabled={!p.canAllow} onclick={() => send({ type: 'approve', id: p.id })}>Allow</Button>
          {:else if p.state !== 'denied'}
            <Switch label="{p.name} on" checked={p.on} onchange={(on) => send({ type: 'pluginOn', id: p.id, value: on })} />
          {/if}
        </div>
        <span class="chevron"><ChevronRight size={16} strokeWidth={2} aria-hidden="true" /></span>
      </div>
    {:else}
      <div class="row empty">No plugins yet.</div>
    {/each}
  </SettingsGroup>
</Pane>

<style>
  .row {
    display: flex; align-items: center; gap: var(--space-5); min-height: 52px; padding: var(--space-3) var(--space-4) var(--space-3) var(--space-5);
    cursor: default; outline: none;
  }
  .row:hover { background: var(--hover); }
  .row:focus-visible { box-shadow: inset 0 0 0 2px var(--accent); }
  .icon { color: var(--text-2); display: grid; place-items: center; flex: none; }
  .text { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 1px; }
  .name { font-size: var(--text-base); }
  .sub { font-size: var(--text-sm); color: var(--text-2); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .control { flex: none; display: flex; align-items: center; gap: var(--space-4); }
  .chevron { color: var(--text-3); display: grid; place-items: center; flex: none; }
  .empty { color: var(--text-2); font-size: var(--text-sm); }
  .empty:hover { background: none; }
</style>
