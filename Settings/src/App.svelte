<!-- GoobBar's settings window: General and Music Sources, then a Plugins heading with the list of every plugin and
     a page per plugin (its status, switches, settings, permissions, place on the bar). GoobKit's framed window: the
     sidebar sits on the frame under the traffic lights, the page in the outlined card. -->
<script>
  import { AppWindow, Sidebar, SidebarItem } from '@goobkit/ui'
  import Settings from '@lucide/svelte/icons/settings'
  import Blocks from '@lucide/svelte/icons/blocks'
  import AudioLines from '@lucide/svelte/icons/audio-lines'
  import { host } from './bridge.svelte.js'
  import { nav } from './lib/nav.svelte.js'
  import { pluginIcon } from './lib/icons.js'
  import General from './panes/General.svelte'
  import Plugins from './panes/Plugins.svelte'
  import Plugin from './panes/Plugin.svelte'
  import Sources from './panes/Sources.svelte'

  const plugins = $derived(host.s?.plugins ?? [])
  const waiting = $derived(plugins.filter((p) => p.state === 'waiting').length)
  const shown = $derived(nav.page.startsWith('plugin:') ? plugins.find((p) => `plugin:${p.id}` === nav.page) : null)
  const go = (page) => () => (nav.page = page)
</script>

<AppWindow sidebarWidth={210}>
  {#snippet sidebar()}
    <Sidebar label="Settings">
      <SidebarItem icon={Settings} label="General" selected={nav.page === 'general'} onclick={go('general')} />
      <SidebarItem icon={AudioLines} label="Music Sources" selected={nav.page === 'sources'} onclick={go('sources')} />
      <p class="gk-sidebar-heading">Plugins</p>
      <SidebarItem icon={Blocks} label="All Plugins" badge={waiting} selected={nav.page === 'plugins'} onclick={go('plugins')} />
      {#each plugins as p (p.id)}
        <SidebarItem icon={pluginIcon(p)} label={p.name} selected={nav.page === `plugin:${p.id}`} onclick={go(`plugin:${p.id}`)} />
      {/each}
    </Sidebar>
  {/snippet}
  {#if host.s}
    {#if nav.page === 'sources'}<Sources />
    {:else if nav.page === 'plugins'}<Plugins />
    {:else if nav.page.startsWith('plugin:')}
      {#if shown}<Plugin plugin={shown} />{:else}<Plugins />{/if}
    {:else}<General />
    {/if}
  {/if}
</AppWindow>
