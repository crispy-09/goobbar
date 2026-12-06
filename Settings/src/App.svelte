<!-- GoobBar's settings window: a sidebar of panes, as in every Goob app. Each plugin that declares settings gets a
     pane of its own (the media plugin's is "Now Playing"). -->
<script>
  import { AppWindow, Sidebar, SidebarItem } from '@goobkit/ui'
  import Settings from '@lucide/svelte/icons/settings'
  import Music from '@lucide/svelte/icons/disc-3'
  import Blocks from '@lucide/svelte/icons/blocks'
  import AudioLines from '@lucide/svelte/icons/audio-lines'
  import { host } from './bridge.svelte.js'
  import General from './panes/General.svelte'
  import PluginSettings from './panes/PluginSettings.svelte'
  import Plugins from './panes/Plugins.svelte'
  import Sources from './panes/Sources.svelte'

  let current = $state('general')
  const withSettings = $derived((host.s?.plugins ?? []).filter((p) => p.settings?.length))
  const waiting = $derived((host.s?.waiting ?? []).length)
</script>

<AppWindow sidebarWidth={200}>
  {#snippet sidebar()}
    <Sidebar label="Settings">
      <SidebarItem icon={Settings} label="General" selected={current === 'general'} onclick={() => (current = 'general')} />
      {#each withSettings as p (p.id)}
        <SidebarItem icon={Music} label={p.name} selected={current === p.id} onclick={() => (current = p.id)} />
      {/each}
      <SidebarItem icon={AudioLines} label="Music Sources" selected={current === 'sources'} onclick={() => (current = 'sources')} />
      <SidebarItem icon={Blocks} label="Plugins" badge={waiting} selected={current === 'plugins'} onclick={() => (current = 'plugins')} />
    </Sidebar>
  {/snippet}
  {#if host.s}
    {#if current === 'general'}<General />
    {:else if current === 'sources'}<Sources />
    {:else if current === 'plugins'}<Plugins />
    {:else}
      {@const p = withSettings.find((x) => x.id === current)}
      {#if p}<PluginSettings plugin={p} />{:else}<General />{/if}
    {/if}
  {/if}
</AppWindow>
