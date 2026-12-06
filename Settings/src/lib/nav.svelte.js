// Which page the settings window shows: 'general', 'sources', 'plugins' (the list) or 'plugin:<id>'.
export const nav = $state({ page: 'general' })
export const openPlugin = (id) => { nav.page = `plugin:${id}` }
