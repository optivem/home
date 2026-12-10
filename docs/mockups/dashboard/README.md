# Workspace dashboard mockups

Mockups for the action-first workspace dashboard (optivem/claude-skills#664). Open any file in a browser. Numbers are partly sample; each page says which.

| File | What it tries |
|---|---|
| `v1-tiles-and-sections.html` | Clickable KPI tiles, details grouped per repo |
| `v2-flow-and-moves.html` | Flow line from intake to done, plus a ranked "Your moves" list |
| `v3-status-split.html` | Stuck first, then every open ticket in exactly one status, per repo on click (not chosen: an inventory) |
| `v4-lanes-moves-in-flight.html` | Pipelines and features lanes, ranked moves, "In flight" runs and tickets with stale flags, "All fine" folded |
| `v5-flow-views.html` | v4 plus standard flow views: aging chart of work in flight (stale = past your own 95% band with nobody on it), created vs closed per week, cumulative flow diagram |
| `v6-status-checks.html` | The 8-check status page: each red or amber row says what is wrong, the fix command and the tickets behind it; flow pictures folded below |
| `v7-cheap-build.html` | v6 cut to what a ~28-call build can show (today's build: 1,323 calls); each row shows its cost, the build's call count in the footer, refresh button; real data from the Dec 10 build |
| `v8-setup-split.html` | **Current, awaiting approval (optivem/claude-skills#670)**: v7 with far less text (each row: one line, the fix commands, the tickets); one-off setup (Actions on, watchers exist, labels, setup run on each computer) split into its own section at the top, apart from the ongoing checks |
