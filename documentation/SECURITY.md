# Security model

1. **Browser**: the extension is scoped to `plugins.omarchy.org` only.
2. **Native host manifest** pins allowed origins/add-ons to the known
   extension IDs (Chrome family: path-derived unpacked, key-pinned packed,
   CWS item; Firefox: self-distribution + AMO listing) — no other extension
   can talk to it.
3. **Host** re-validates every action against a fresh live catalog fetch;
   forged payloads for manual-setup or compatibility-failed plugins are
   rejected.
4. **Wizard** is the consent gate: it re-validates the request (fresh
   catalog entry, repository manifest, live local plugin list), shows what
   will happen, and runs the official `omarchy plugin` CLI only after you
   confirm; the host rejects toggles for plugins not in the marketplace
   catalog.
5. Installs the repo's current HEAD, which may differ from the marketplace's
   verified snapshot — the wizard says so.
6. **Wizard UI**: its only text input (the plugin search field) stays
   read-only unless it holds active focus, so an idle field never triggers
   the automatic clipboard retrieval that writable Qt text inputs perform on
   Wayland (unbounded data-offer reads can otherwise stall the shell).
7. **Update pin**: every update confirmation carries the exact commit its row
   showed (`id:sha` from the published snapshot). The bar re-resolves the id
   against the live poll and refuses the row when that candidate moved while
   the confirmation was open, so the worker is never handed a commit the user
   did not confirm (verified updates fast-forward to exactly that sha).
8. **No implicit clipboard writes**: the extension's Install button only
   summons the desktop wizard — it never auto-clicks the marketplace's Copy
   button, so cancelling the wizard leaves the clipboard untouched. Copying
   the install command stays an explicit click on the site's own button.
