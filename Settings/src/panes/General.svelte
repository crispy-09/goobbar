<script>
  import { SettingsPane, SettingsGroup, SettingsRow, Switch, Segmented, Notice, Button } from '@goobkit/ui'
  import { host, send } from '../bridge.svelte.js'
  const s = $derived(host.s)
</script>

<SettingsPane title="General">
  <SettingsGroup title="Touch Bar" footer={s.bar.lyricsBar ? 'LyricsBar is running and has the Touch Bar; turning this on takes it.' : 'Off gives the Touch Bar back to the system’s own controls. Album Art shows the cover of what plays, and the wallpaper otherwise.'}>
    <SettingsRow title="Show GoobBar on the Touch Bar">
      <Switch checked={!s.bar.hidden && !s.bar.lyricsBar} onchange={(on) => send({ type: 'barShown', value: on })} />
    </SettingsRow>
    <SettingsRow title="Background">
      <Segmented value={s.background} options={[{ value: 'wallpaper', label: 'Wallpaper' }, { value: 'artwork', label: 'Album Art' }, { value: 'black', label: 'Black' }]}
        onchange={(v) => send({ type: 'background', value: v })} />
    </SettingsRow>
  </SettingsGroup>

  <SettingsGroup title="Buttons" footer="At the right end of the bar. Behind ‹ shows a button only while ‹ is open. Touch Brightness, Volume or Keyboard Brightness for a slider, or slide a finger across the button. The Library button is in Now Playing’s settings.">
    {#each s.strip as b (b.id)}
      <SettingsRow title={b.title} description={b.available ? '' : 'Not on this Mac'}>
        <Segmented value={b.place} disabled={!b.available} options={[{ value: 'bar', label: 'On the Bar' }, { value: 'more', label: 'Behind ‹' }, { value: 'off', label: 'Off' }]}
          onchange={(v) => send({ type: 'stripButton', id: b.id, value: v })} />
      </SettingsRow>
    {/each}
  </SettingsGroup>

  <SettingsGroup title="Menu bar" footer="Without the icon, open GoobBar again from the Applications folder to reach these settings.">
    <SettingsRow title="Show in the menu bar">
      <Switch checked={s.menuBarIcon} onchange={(on) => send({ type: 'menuBarIcon', value: on })} />
    </SettingsRow>
  </SettingsGroup>

  <SettingsGroup title="Startup">
    <SettingsRow title="Open at login">
      <Switch checked={s.login === 'on' || s.login === 'approval'} onchange={(on) => send({ type: 'login', value: on })} />
    </SettingsRow>
  </SettingsGroup>
  {#if s.loginError}<Notice tone="error">Couldn’t change Open at Login: {s.loginError}</Notice>{/if}
  {#if s.login === 'approval'}
    <Notice tone="warning">macOS needs you to allow GoobBar in Login Items.
      <Button variant="plain" size="sm" onclick={() => send({ type: 'openLoginItems' })}>Open Login Items</Button></Notice>
  {/if}

  <SettingsGroup title="Colours">
    <SettingsRow title="Suite colour" description="Chosen in any Goob app’s Appearance settings; GoobBar follows it.">
      <span class="swatch" aria-hidden="true"></span>
    </SettingsRow>
  </SettingsGroup>
</SettingsPane>

<style>
  .swatch { width: 20px; height: 20px; border-radius: 50%; background: var(--accent); box-shadow: inset 0 0 0 1px var(--separator); }
</style>
