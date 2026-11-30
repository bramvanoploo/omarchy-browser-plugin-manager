# Security model

1. **Browser**: the extension is scoped to `plugins.omarchy.org` only.
2. **Native host manifest** pins allowed origins/add-ons to the known
   extension IDs (Chrome family: path-derived unpacked, key-pinned packed,
   CWS item; Firefox: self-distribution + AMO listing) — no other extension
   can talk to it.
3. **Host** re-validates every action against a fresh live catalog fetch;
   forged payloads for manual-setup or compatibility-failed plugins are
   rejected. The one exception is `placement` (bar-icon layout config, not
   an install): it validates against local state only, so the Position
   button keeps working when the catalog is unreachable.
4. **Wizard** is the consent gate for every mutating action, toggles
   included: it re-validates the request (fresh catalog entry, repository
   manifest, live local plugin list), shows what will happen, and the
   official `omarchy plugin` CLI runs only after you confirm. Enable and
   disable reach it through the same host gate as installs — the host
   validates the toggle against live state and the catalog, then summons
   the wizard; it never runs a mutating CLI command itself. Only the
   desktop-side switches (the bar widget's popup and the settings panel's
   Manage rows) run `omarchy plugin enable|disable` straight away: there
   the click in the widget is the request, and the toggle offered is one
   the host's own live state report allowed. Either way, the host rejects
   toggles for plugins not in the marketplace catalog.
5. Installs the repo's current HEAD, which may differ from the marketplace's
   verified snapshot — the wizard says so.
6. **Wizard UI**: its only text input (the plugin search field) stays
   read-only unless it holds active focus, so an idle field never triggers
   the automatic clipboard retrieval that writable Qt text inputs perform on
   Wayland (unbounded data-offer reads can otherwise stall the shell).
7. **Update pin**: every verified update confirmation carries the exact
   commit its row showed (`id:sha` from the published snapshot). The bar
   re-resolves the id against the live poll and refuses the row when that
   candidate moved while the confirmation was open, so the worker is never
   handed a commit the user did not confirm (verified updates fast-forward
   to exactly that sha). Unverified updates are an explicit opt-in that
   tracks the live tip by design — their spec carries no pin and applies
   whatever the resolver reports at run time.
8. **No implicit clipboard writes**: the extension's Install button only
   summons the desktop wizard — it never auto-clicks the marketplace's Copy
   button, so cancelling the wizard leaves the clipboard untouched. Copying
   the install command stays an explicit click on the site's own button.
9. **Release tooling** (`browser/store/bin/`, maintainer-only, never
   shipped): store credentials live only in `~/.config/plugbrug/store.env`,
   and the scripts refuse a group- or world-readable copy instead of
   trusting the operator. They never reach command arguments —
   `/proc/<pid>/cmdline` is world-readable to every local process — so the
   Chrome token mint pipes them through curl's stdin config and AMO signing
   passes them as environment variables to a pinned `web-ext` version.
