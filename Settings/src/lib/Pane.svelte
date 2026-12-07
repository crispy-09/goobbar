<!-- GoobKit's SettingsPane with room for buttons beside the title (Add Plugin…) and a way back above it. Inside the
     framed window's card it draws no background (--gk-pane-bg) and --gk-titlebar is 0, exactly as SettingsPane. -->
<script>
  let { title, back = undefined, actions = undefined, children } = $props()
</script>

<div class="pane gk-scroll">
  <div class="inner">
    {#if back}<div class="back">{@render back()}</div>{/if}
    <div class="head">
      <h2>{title}</h2>
      {#if actions}<div class="actions">{@render actions()}</div>{/if}
    </div>
    {@render children?.()}
  </div>
</div>

<style>
  .pane { height: 100%; background: var(--gk-pane-bg, var(--surface)); }
  .inner { max-width: 620px; margin: 0 auto; padding: calc(var(--space-6) + var(--gk-titlebar, 0px)) var(--space-7) var(--space-8); display: flex; flex-direction: column; gap: var(--space-7); }
  .back { margin: calc(-1 * var(--space-4)) 0 calc(-1 * var(--space-5)) calc(-1 * var(--space-4)); }
  .head { display: flex; align-items: center; justify-content: space-between; gap: var(--space-5); }
  h2 { margin: 0; font-size: var(--text-2xl); font-weight: var(--weight-semibold); min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .actions { display: flex; gap: var(--space-4); flex: none; }
</style>
