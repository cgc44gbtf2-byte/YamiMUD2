# Testing

The whole suite runs with the Ruby standard library (`minitest`, `rake`).

```sh
rake test               # everything (1.0.12: ~2,950 s on 2 CPUs, 2,243 runs, about 1,128,000 assertions)
YAMIMUD_TEST_SELECTOR=select rake test   # same suite on the IO.select fallback reactor
rake test:unit          # subsystems in isolation
rake test:integration   # real TCP clients against a live engine
rake test:parallel      # the same suite split over one process per CPU (~320 s on 2 CPUs)
rake test:parallel[4]   # ...or over 4
rake test:timings       # refresh test/timings.json (per-file seconds) from a verbose run
```

Coverage, benchmarks and the other tools: [DEVELOPMENT.md](DEVELOPMENT.md) *(1.0.30)*.

`rake test:parallel` *(0.28.0)*:
- It deals files out longest first, by `test/timings.json`, or by size for a file not listed there.
- Each worker runs only the test classes its own files define. Some test files require others to reuse their classes, and would otherwise run those tests twice.
- Output goes to `tmp/test-worker-N.log`, and the task fails if any worker fails.
- Measured on 2 CPUs: 1,052 runs in 316 s of wall time, against about 580 s for `rake test`.
- `rake test` remains the reference run for releases.

Protocol tests use a scripted client that behaves like Mudlet: it answers negotiation, cycles MTTS, decompresses MCCP2 and collects GMCP, MSDP and MSSP. They cover negotiation, every GMCP message, GMCP auto-login, MSDP reporting, MSSP over Telnet and plain text, TLS sessions and garbage handshakes, and malformed GMCP/MSDP payloads. Copyover tests run the real launcher as a child process. They check that a Mudlet-style client, a plain client and a not-yet-logged-in client survive a hot reboot with new code loaded and MCCP renegotiated, that a TLS player reconnects to their link-dead character, that a broken content pack aborts the copyover safely, and that nothing is logged as an error.

Vehicles (docs/VEHICLES.md#tests) are tested at unit level (every required property of the milestone), over Telnet/GMCP, through the Studio, and with the real launcher (SIGKILL with vehicles in play: docking, routes, remote control, construction). Every integration test fails if the server caught an error and carried on (`Log.exception`), whether it ran in the test process or as a real server in a child process (whose log is scanned after it stops); a test that causes such errors on purpose declares them with `expect_swallowed(/pattern/)`, and a declared pattern that matches nothing fails too. Leaks are tested in-process (`test_leaks.rb`: play, crafting and construction, world building, the Studio; see the file) and across repeated copyovers of the real server (`test_copyover.rb`). Benchmark result files are checked to carry a version of the series in their name (`test_bench_results.rb`; bench/results/README.md). Combat (docs/COMBAT.md#tests) is tested at unit level (including property, fault-injection and stress tests and the controller/combatant separation), over Telnet/GMCP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). Resources (docs/RESOURCES.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, offline, and with the real launcher (SIGKILL recovery, copyover). Statistics (docs/RPG.md#tests) are tested at unit level, over Telnet/GMCP/MSDP, through the Studio, and with the real launcher (SIGKILL recovery, copyover). The World Building Studio is tested over real HTTP: authentication, CSRF, authorization across universes, draft isolation, concurrent editing, undo/redo, publishing, rollback and the background paths ([docs/STUDIO.md](STUDIO.md#testing)). Other integration tests cover account and character creation, multi-player communication, doors, containers, online building that survives a restart, crashing commands (exceptions, `exit`, stack overflow) not affecting other players, garbage, flood and oversized input, abrupt disconnects, link-dead and reconnect, session takeover, login lockout, permission enforcement, kick and ban, graceful shutdown, journal crash recovery and the data-directory lock.

## How much to run

Test by risk, not by habit. Tests directly affected by a change are never skipped.

| Change | Run |
|---|---|
| Content only | `bin/yamimud --check-content --strict` and the targeted tests |
| Gameplay | the affected unit and integration tests |
| A major gameplay system | the full suite on the primary reactor (epoll) |
| Networking, event loop, sockets, timers, scheduling, connections | the relevant tests on both reactors; the full suite if shared infrastructure is touched |
| An official engine release | the full suite on epoll and on select |

A server installing a release runs only `test/deployment_tests.txt`: keep that list short, without network, and well inside 120 seconds on a small machine.

`YAMIMUD_TEST_SELECTOR=epoll rake test` and `YAMIMUD_TEST_SELECTOR=select rake test` choose the reactor. Widen the run when a change reaches shared infrastructure or something fails unexpectedly. Report what ran, on which reactor, failures, skips and what is still to verify, and claim both reactors only when both were run.

## Randomized stability runs

`test/unit/test_stability.rb` drives combat alone; vehicles, mounts, crews, docking, towing, remote control and fights together; world building through the builders' commands (areas, rooms, exits, doors, exit fields, prototypes, spawning, resets, templates, cloning, generation, bulk edits, zones, area and geography drafts, publishing and rollback, forced and not, in the foreground and as background jobs) with every area and draft compared across each restart and each rollback compared with its revision; and equipment (spawning, giving, dropping, bags, wearing, wear and breakage, repair, enhancement, sockets, crafting and cancelling, splitting stacks, salvage, loot, binding, deaths with corpses, logouts and logins) with item conservation checked across each restart, through random sequences of operations (including saves and restarts), checking invariants after every step: no exception, no reference to anything gone, every occupant listed where its own record says, combat and vehicle control agreeing, engagements consistent, nobody enclosed in a vehicle engaged as a person, resources within bounds, no duplicate entity. On a failure it prints the last operations. Widen the runs with `FUZZ_SEEDS=25 FUZZ_OPS=600 ruby -Ilib -Itest test/unit/test_stability.rb`. The same file holds a regression test for each problem those runs found.

Equipment advancement (0.23.0) has `test/unit/test_advancement.rb` (tracks, tiers, formulas, attribute scaling, atomic advancement and savepoints, resources, services, transfer, stacks, trades, vehicles, lifecycle, a real restart, commands), `test_resonance.rb` (points, slot weights, thresholds, events, vehicles), `test_advancement_fuzz.rb` (randomized advancement, resource movement, transfers, trades and nested rollbacks with resources, materials and events reconciled after every step; `FUZZ_SEED`, `FUZZ_STEPS`, `FUZZ_VERBOSE`) and `test/integration/test_advancement_studio.rb` (the real front end's Advancement and Resonance views under Node, previews, permissions, drafts, publishing, rollback). `bench/advancement_bench.rb` measures views, refreshes and operations. See [ADVANCEMENT.md](ADVANCEMENT.md#tests).

Equipment appearance effects (0.24.0) have `test/unit/test_effects.rb` (validation, activation, stacking, per-instance state, events after commit, every visibility rule, display modes, customization through the economy, temporary effects, unlocks, combined set and resonance effects, scores, environment, persistence, commands, vehicles, GMCP, and a randomized sequence test, `FX_SEED`), `test/integration/test_effects_studio.rb` (the real front end's Equipment effects view, previews, drafts, permissions) and a round in `test_leaks.rb`. `test/unit/test_effects_review.rb` (0.24.1) reproduces each issue of the 0.24.0 review and runs randomized transformations, transfers, light changes, stacks, temporary effects and failed units (`FX_SEED`, `FX_STEPS`).

Entity appearance effects (0.25.0) have:

- `test/unit/test_effects_entities.rb`: roles, sources, attachment points, intensity, states, movement and action lines, observers and disguises, ownership, events and savepoints, persistence, and a randomized test of entity changes;
- `test/integration/test_effects_scene_studio.rb`: the Studio's Scene view and API;
- a round in `test_leaks.rb`.

`bench/effects_bench.rb` measures them, including a busy 15-entity room. Shared helpers are in `test/effects_support.rb`. See [EFFECTS.md](EFFECTS.md#tests).

Companions (0.26.0) have `test/unit/test_companions.rb` (definitions, acquisition, ownership, care, bond, progression, abilities, evolution, rebirth, fusion, breeding, and rollback of failed units), `test/unit/test_companions_world.rb` (following, modes, combat and player-versus-player rules, recovery, summons, synchronization, mounts, stables, logout, restarts with timers once, GMCP, commands), `test/unit/test_companions_review.rb` (0.26.1 review fixes: fusion ingredients, synchronization cleanup, damage sharing, temporary control, capacity, offer revalidation), `test/unit/test_companions_random.rb` (randomized operations with invariants after every step; `COMPANION_SEEDS`, `COMPANION_STEPS`, `COMPANION_REPORT`), `test/integration/test_companions_studio.rb` (the Companions tab and its API) and a round in `test_leaks.rb`. `bench/companions_bench.rb` measures idle cost, owner actions and scale (`COMPANIONS_BENCH_OWNERS`). Shared helpers are in `test/companion_support.rb`. See [COMPANIONS.md](COMPANIONS.md#tests).

Appearance and identity have three files: `test/unit/test_appearance.rb` (data, templates, descriptions, layers, visibility, caching, persistence, permissions, rollback), `test_appearance_identity.rb` (recognition, introductions, aliases, disguises and detection, transformations, person references, targeting, commands, GMCP security, pilots and mechs) and `test_appearance_integration.rb` (pack hooks, the Studio preview, combat narration, real sessions, `who`, events). `test_appearance_visibility_vehicles.rb` (0.22.2) covers vehicles in the dark, hidden and in dim light, sensors (contact labels, locks by what shows, in the dark), crew lists and the GMCP lock, combat condition at each level and at range, and combat history. `test_appearance_visibility.rb` (0.22.1) checks that GMCP and targeting follow perception exactly as text does. `test/integration/test_appearance_studio.rb` runs the Studio's real front end (`public/studio/studio.js`) under Node in a small fake DOM (`test/studio_harness.js`) against a real Studio server: the Appearance tab's views, editing a prototype through the UI, the preview, draft definitions, publishing and rollback, permissions and validation. It is skipped when `node` isn't installed. `bench/appearance_bench.rb` measures names, descriptions, listings and resolution. See [APPEARANCE.md](APPEARANCE.md#tests).

The economy has randomized runs of its own, each auditing the ledger, coins, holds, escrow and the vault as it goes: `test/unit/test_economy.rb` (600 steps of money), `test_economy_commerce.rb` (800 steps of shops and trades), `test_economy_services.rb` (500 steps of markets, contracts and businesses) and `test_economy_logistics.rb` (400 steps of the whole economy with production and freight, ending with a restart that must reproduce it exactly) and `test_economy_finance_fuzz.rb` (400 steps of player banks, secured loans, liens, foreclosures, trades of vehicles and businesses and tolls, also ending with a restart). `test_economy_savepoints.rb` (0.22.1) covers savepoints: guarded records and vehicle ownership at several depths, rollback order, events of failed units, change, partial-stack trades and event suppression during refunds. It includes 300 random nested payments. `test_economy_savepoint_fuzz.rb` runs 250 random steps: nested units that fail at random depths, guarded records checked against a model, partial-stack trades opened, refused, cancelled and completed inside failing units, and appearance changes. After every step it checks the ledger, coins, holds, reservations and goods conservation. Pick a seed with `FUZZ_SEED=n`. See [ECONOMY.md](ECONOMY.md#tests).

## Integration and security tests (0.27.0)

- `test/integration/test_permission_audit.rb` holds who may do what as tables: every command's capability and every Studio route's level (anyone, area builders, admins), each with a real request.
  - Everyone below a route's level must be refused (401 or 403) and someone allowed must succeed.
  - Staff commands are tried inside and outside their user's areas.
  - A new staff command, route or shared alias fails until it is classified.
- `test/integration/test_whole_engine_random.rb` runs three players over telnet through every system at once.
  - After every burst it checks world integrity, the ledger, companions, combat and resources.
  - Every second burst it restarts the engine and compares each player's money, items, room and companions.
  - Settings: `WHOLE_SEEDS` (e.g. `1-6`), `WHOLE_STEPS` (default 120), `WHOLE_REPORT=1` to print the events seen.
- `test/integration/test_hostile_input.rb` fuzzes the telnet parser, real hostile connections (after which a clean player must still play) and every Studio route. Settings: `HOSTILE_ROUNDS`, `HOSTILE_SEED`.
- `test/integration/test_hostile_content.rb` sends 27 kinds of misbehaving content code through an event handler, a scheduled task and a pack command. The server must keep serving, the world must stay whole, and each failure must be logged against its content.
- `YAMIMUD_SWALLOWED=path` writes every error the engine caught and carried on from, with a backtrace, to `path`. Integration tests already fail on any such error. This is for finding the cause in long randomized runs.


## Upgrades, backups, content and docs (0.29.0)

- **Saved fields:** `test/unit/test_save_format.rb` pins each kind of entity's saved fields to the data schema, read from the `to_h` source. Adding a field fails it until the schema is bumped with a migration.
- **Upgrades:** `test/integration/test_upgrades.rb` boots this engine on data written by earlier releases (`test/fixtures/saves/`, with how to add one). Players log in with their old passwords, and money, worn equipment, companions and vehicles must come through. The test also runs the world integrity check, the ledger audit and `fsck`, and restarts on the migrated data.
- **Backups:** `test/integration/test_backups.rb` drives the real launcher: list, check, a restore refused while the server runs, a restore, then a login. A backup from a newer engine must be refused with nothing changed.
- **Content:** `test/unit/test_content_checker.rb` keeps the bundled packs clean under `--check-content --strict`, and checks that every kind of mistake is reported.
- **Docs:** `test/unit/test_docs.rb` checks that:
  - every relative link and heading anchor in the docs resolves;
  - every setting is in `config/yamimud.yml`;
  - every launcher option is in OPERATIONS.md;
  - `docs/COMMANDS.md` matches the code;
  - the README names this version.

## Presentation (1.0.0)

- **Unit** (`test/unit/test_presentation.rb`): headers, tables, bars, wrapping and pages measured without colour tags, in Unicode, ASCII and screen-reader modes; themes and their validation; preferences stored, validated, reset and saved with the character; server defaults; prompts from the game's own resources, with sections that disappear out of combat; message templates (engine, pack, Studio record); help (categories, aliases, commands from their metadata, search, permissions, compact mode, pack topics and categories); combat lines by viewpoint, role and mode; HTML previews. (1.0.17) Help pages short and linked: the index within a screen and in columns, commands in columns, the topics page by category, `help topics all` naming every topic, every label finding the very topic it links to, links never cut at 40, 60 or 120 columns and whole for MXP, a screen reader hearing one list.
- **Over real connections** (`test/integration/test_presentation_clients.rb`): widths from NAWS and from the preference; a client that refuses UTF-8 and announces a screen reader; preferences and a custom prompt kept across logins; brief room views; help by role and paging; WebSocket with GMCP unchanged.
- **The Studio** (`test/integration/test_presentation_studio.rb`): the Presentation tab in the real front end under Node (help, themes, messages, prompt designer, output preview), and admins' help files and message records through drafts, validation and publishing. The new routes are in the permission audit and the hostile-input sweep.

## Stability (1.0.0)

- **The public surface:** `test/unit/test_public_api.rb` compares it with `test/fixtures/api.json` ([STABILITY.md](STABILITY.md)). Anything removed or renamed fails it as a breaking change. Anything added fails it until recorded with `bin/gen-api-manifest`. Deprecated settings must still work and warn.
- **Minitest 6:** `test/test_helper.rb` behaves as Minitest 6 does where 5 only warns. `assert_equal` with a `nil` expected value fails; use `assert_nil`.


## Expansions, recovery and releases since 1.0.9

| File | What it proves |
|---|---|
| `unit/test_seed_expansion.rb` | expansions: dependencies, conflicts and their dependents, identical vs different, intra-expansion collisions, version order, unreachable rooms, all-or-nothing on interruption, invalid plans refused, repairs, a read-only preview (file contents compared before and after, with primary and fallback recovery pending), copyover refused while one is pending |
| `integration/test_fallback_isolation.rb` | fallback identity: renamed, moved, cloned and restored data directories, changed fallback location, foreign, damaged and unowned journals, adoption (confirmation, duplicates, interruption, ledger) |

(1.0.11)

| File | What it proves |
|---|---|
| `integration/test_fallback_isolation.rb` (16) | recovery generations: the same backup restored twice, different backups, an interrupted restoration, a pre-1.0.9 backup |
| `unit/test_combat_contribution.rb` | merged engagements, several enemies, strangers, enemies, bystanders, bounds on support, companions and owners, a disconnect, the part of who left the game (1.1.9) |
| `unit/test_content_names.rb` | name resolution: the place's pack, choices elsewhere, namespaced ids, validation's list |

(1.0.12)

| File | What it proves |
|---|---|
| `unit/test_combat_feed.rb` (15) | a seeded fight against a boss read as little as possible and in every mode with every option comes out the same (every strike and resource); each mode tells the logged amounts; condensed party lines add up to the log; filters never hide what matters; summaries against the log; ASCII, screen readers and the colour-blind theme; builders' templates and settings; preferences through a restart and a copyover; commands; a mech's system damage; transformations |
| `integration/test_presentation_studio.rb` | the Combat view of the Presentation tab in the real front end |
| `unit/test_webclient_hud.rb` | the web client's combat HUD under Node (`test/webclient_harness.js`): a boss's bar, phase, target and notes, effects with time left and stacks, cooldowns by name, party vitals and companions' health, text size kept in the browser, from GMCP alone; (1.0.16) the techniques row: the automation toggle, entry statuses and shortcut buttons that send their word, names as text; (1.0.18) cooldowns counted down by the client's clock, a technique not usable for another reason still dimmed |
| `unit/test_shortcuts.rb` (6) | (1.0.16) technique shortcuts in the engine: content aliases checked at load (two actions', a command's, reserved, a direction, badly formed, a creature's) and reported by `--check-content`; a default alias and a name used as commands, at the target; a command's name never shadowed, an abbreviation shadowed with notice; ambiguity runs nothing (`perform` too); a player's own kept by id through a rename and a save; switching a default off, the limit, the off switch |
| `unit/test_deployment_async.rb` (+2, 1.0.20) | a dead worker reports its error line, not its backtrace's end; under Landlock a file named in the rules is read through its link and nothing beside its target, name lookups, `net/http`, the certificate store and a worker starting under the inherited sandbox all work |
| `unit/test_combat_ranged.rb` (`test_reloading_says_what_happens`, (1.0.24) `test_a_reload_is_for_the_weapon_it_began_on`) | (1.0.23) a reload that can't happen refused at once with its reason (no ammunition, already loaded, no magazine with the rounds carried, nothing to reload); a real one loads after its time; ammunition gone mid-reload told then, the reload cancelled (no performed or completed events); a weapon swapped in mid-reload never loaded, nothing spent |
| `unit/test_protocols.rb` (`test_self_signed_names_ip_addresses_as_addresses`) | (1.0.25) an IP address in `tls.hostname` recorded as an address and matched by clients (IPv4, IPv6, mixed with a domain); the same names however written keep the certificate, other names, one made before 1.0.25 or an unreadable one make it again; the key stays 0600 |
| `unit/test_launch_guard.rb` (4) | (1.0.29) an older copy beside a newer release, and a release started without its data, refused by the real launcher; what may start; offline commands unaffected |
| `unit/test_gmcp_packages.rb` (6) | (1.0.28) the registry of GMCP packages: versions, owners, configuration and conditions; every package the code sends is registered and nothing else; systems switched off or without content left out; packs loaded, reloaded and unloaded; the list in docs/PROTOCOLS.md is exact |
| `integration/test_gmcp_advertise.rb` (12) | (1.0.28) the server's `Core.Supports.Set`: first after the agreement, its bytes, once each time, apart from the client's list, strict filtering, switched off, clients without GMCP, reconnection, TLS, both WebSocket forms; (1.0.29) staff watching: what is shown and hidden, who may watch whom, floods. Copyover: `integration/test_copyover.rb`; the web page: `unit/test_webclient_hud.rb` |
| `unit/test_deployment_first_update.rb` (6), `unit/test_release_smoke.rb` (1) | (1.0.27) a first in-place update of an ordinary installation: `content_dir: auto` follows the release only under a supervisor and never leaves the installation; content the sandbox keeps read-only refused before maintenance; which files make a migration; a release's own short test list. The smoke test boots the whole bundled universe, plays, saves and hot-boots |
| `unit/test_local_import.rb` (12) | (1.1.0) releases from this machine: ZIP, TAR and folders extracted alike and named by their version; unsafe, damaged and oversized ZIPs refused, with 400 randomly damaged ones; approved folders only, whatever links say; checksums; who may import; no network; what the sandbox may read |
| `unit/test_pack_loading.rb` (9) | (1.1.2) each pack with only what it needs, checked strictly and booted; the smallest server; the showcase with any of them; the ready-made configuration |
| `unit/test_showcase.rb` (23) | (1.1.2) the optional showcase: its ways, free food and its limits, eating in and out of a fight in all six modes, what the gallery may show, the purse once |
| `unit/test_commands_fuzz.rb` (2) | (1.1.2) every command as a player and as an owner with nothing, nonsense, huge numbers and markup: none fails inside or says something half-made |
| `unit/test_queues_stay_small.rb` (2) | (1.1.2) queues whose entries are replaced don't pile up, and lose nothing that counts |
| `unit/test_help_descriptions.rb` (5) | (1.1.2) every help page describes its subject in three lines or more |
| `integration/test_webui.rb` (19) | (1.1.3) the server's side of the web client over real WebSockets: only clients that ask get it; people, items, quests and techniques as the world has them; references that act on exactly one thing; the map without unexplored, hidden, unmapped or private rooms; what each line is; one-time keys; limits and malformed requests |
| `integration/test_browsers.rb` (3) | (1.1.5) the page and its connection as Firefox and DuckDuckGo on four systems ask for them; scripts and style sheets without what only one browser has. `YAMIMUD_BROWSER=firefox`, `webkit`, `duckduckgo` or `like-firefox` chooses the browser of the tests that need one ([Browsers](WEB_CLIENT.md#browsers)) |
| `webclient/real.rb` | (1.1.7) not part of the suites: a walk through the game and the Studio in the browsers people have, on computers and telephones ([how](WEB_CLIENT.md#browsers)) |
| `integration/test_webclient_browser.rb` | (1.1.3) the client in Chromium (`test/webclient/browser.js`): signing in, fights, hotbar, keys, map, settings, reconnecting, twenty thousand lines, phone sizes, the on-screen keyboard, contrast and names of controls, and markup, addresses and malformed messages that must do nothing. Needs Node.js with Playwright; skipped without |
| `unit/test_webui_assets.rb` (10) | (1.1.3) its files: what can be fetched, content policy, caching, nothing from elsewhere, no text made into markup |
| `unit/test_webui_theme.rb` (4) | (1.1.3) `web_theme` and `web_client`: checked data only |
| `unit/test_mapping_layout.rb` (10), `integration/test_mapping_definitions.rb` (18), `integration/test_mapping_knowledge.rb` (10), `integration/test_mapping_routes.rb` (15), `integration/test_mapping_travel.rb` (21), `integration/test_mapping_autopilot.rb` (15, 1.1.5), `integration/test_mapping_gmcp.rb` (9), `integration/test_mapping_showcase.rb` (4), `integration/test_mapping_studio.rb` (8), `integration/test_mapping_studio_browser.rb` (1) | (1.1.4) maps, routes, travel and services: [what each covers](MAPPING.md#tests). The last needs Node.js with Playwright and is skipped without |
| `integration/test_environs_exposure.rb` (19), `test_environs_aquatic.rb` (16), `test_environs_flight.rb` (9), `test_environs_space.rb` (18), `test_environs_combat.rb` (16), `test_environs_systems.rb` (9), `test_environs_persistence.rb` (8), `test_environs_studio.rb` (6) | (1.1.5) water, air and space: what places do and what protects; swimming, diving, boats, flooding, sinking and raising; flight, falls and winds; orbit, airlocks, life support and jumps; weapons under water and in space, arcs, locks, shields, point defense, crews; companions, extraction, construction, routes and the examples of the document; saving, restart, hot reboot, a kill in the middle, going back; the Studio. `TEST_PHASE=night` runs them at night |
| `unit/test_logic.rb` (32) | (1.1.9) triggers and rules: every kind of condition, nested; triggers at rooms, exits, areas, things, NPCs, players and the world, and at those who only see it; before (refused) and after; order, cooldowns, limits, chance; all or nothing, also when an action fails late; circles; rewards once, also across a restart; what builders may write and how far it reaches, nothing is ever evaluated; names that lead nowhere and conditions that contradict themselves; the examples of docs/LOGIC.md and `examples/` |
| `unit/test_logic_timers.rb` (10) | (1.1.9) timers that are kept: each downtime policy, suspending, no second one after a restart, a hot reboot or a reload, those of things and of players, only plain data on the disk |
| `unit/test_logic_leaks.rb` (2) | (1.1.9) people and things that come and go with triggers, timers, tracing and previews, and 20 reloads, leave nothing in memory |
| `unit/test_fight_leaks.rb` (3) | (1.1.9) who fought, sat down or had a long effect or state and left the game is held by nobody, also not by a fight that never ends; the seat is free; an effect still ends in time |
| `unit/test_logic_demo.rb` (7) | (1.1.9) the optional pack `logic_demo` played through, and that it keeps to itself |
| `unit/test_exchange.rb` (9) | (1.1.9) content as files: a region into another game by JSON and YAML; conflicts left, replaced and renamed; what is invalid, or fails in the middle, changes nothing; damaged and hostile files; a pack as data; the command from file to undo; no private data |
| `unit/test_selective_reload.rb` (7) | (1.1.9) parts of a pack: only they change, old registrations go, timers go on, what would break is refused, a failure puts the old ones back |
| `integration/test_diagnostics.rb` (5) | (1.1.9) `engine` over real connections: who may see it, every page, measuring and tracing without anybody's words, handlers switched off and on, network traces, snapshots |
| `integration/test_message_kinds.rb` (3) | (1.1.9) kinds of messages over Telnet and GMCP: hidden kinds, warnings and answers that are always shown, marks for screen readers, what clients are told |
| `integration/test_logic_studio.rb` (7) | (1.1.9) the Studio's three new pages and their API, from the editor through draft and publishing into the game, previews that change nothing, permissions, import and undo; the pages in a real browser |
| `integration/test_workload.rb` (1) | (1.1.9) half a minute of `bench/workload.rb` on a real server: players who come, fight, lose their connection and come back while packs are reloaded, with a hot reboot |
| `unit/test_world_v08.rb` (`test_many_jobs_take_turns_within_one_slice`) | (1.1.4) many background jobs hold the loop no longer than one, and take turns |
| `unit/test_basic_attacks.rb` (7) | (1.0.36) basic attacks every round beside techniques: as many as the weapon and Speed allow, worth what they were; `attack` costs no round; slow weapons; off unless asked |
| `unit/test_help_reference.rb` (6) | (1.0.36) a page for every statistic, resource, skill, technique, state and a pack's own kind, without internal names; its numbers against the fight's own |
| `unit/test_stock_and_outfits.rb` (5) | (1.1.1) everyone armed from the start, once; full names and hundreds; new goods and bulk stock; vehicles at a dealer's; harmful techniques practised |
| `integration/test_multiplayer.rb` | (1.1.0) eight players at once on the real server, Telnet and TLS, all packs, rounds: talk, a party, a boss, one item and eight hands, a hot reboot in the fight, quit and return |
| `integration/test_upgrades.rb` (2) | also (1.1.0) a save written by 1.0.0 opened as it is |
| `integration/test_deployment_supervisor.rb` | also (1.0.27) a one-folder installation, run by itself first, updated from a supervisor started with no options, sandboxed; (1.0.29) the deployment lock released afterwards |
| `unit/test_newcomer_engine.rb` (7) | (1.0.26) in any game: near spellings by edit distance, named and never run; staff commands, hidden things and exits never named; "what?" before a usage line; the off switch; `command_completed` and `command_failed`; practice targets struck in a safe room, withholding skills and records |
| `unit/test_score.rb` (8) | (1.0.19) the score sheet read from its systems; modes and single sections; a name that fits two named back; customizing, kept through a save; looking changes nothing; every width and a screen reader; packs' sections; a game without most systems |
| `unit/test_help_content.rb` (3) | (1.0.19) every command a help topic names exists; every topic reads within 40, 80 and 120 columns with whole links; `skills` and `techniques` as single tables, a technique's card |
| `unit/test_autotech.rb` (21) | (1.0.16) automatic techniques in the engine, deterministic: priority order with the next used while the first cools, cooldowns kept, the basic attack between, never two at once; a heal at its threshold (50%: no; 30%: yes); a reserve holding a technique back, its override; an ultimate first in the list not stalling the next and used only with permission; `automation: never` refused; a buff not refreshed unless asked; a typed action before the automatic ones; nothing outside a fight, against a bystander, or for a link-dead player; PvP automation switched off; targets that don't fit refused; settings kept through a save, the status box in words within 66 columns; conditions refused in words; the global switch; rotations saved, switched mid-fight without resetting a cooldown, renamed and deleted, limited to 8; GMCP `Char.Techniques`/`Char.Autotech` with names and no internal ids, change-only; a misspelt state refused; ten players at once (each served, cooldowns kept, never two actions of one fighter at once, the same sequence twice, 60 s simulated well under 30 s); stopping when the fight ends and for the fallen, settings kept; (1.0.18) an automatic area attack hitting the foe and not a bystander (typed, unchanged), PvP counting companions as their owners' on both sides, companions keeping the owner's reserves, unreachable foes neither near nor in melee nor at range, rotation names that fit two refused, `Char.Techniques` sent again when a cooldown begins, a technique is learned or staff restore |
| `integration/test_prompt_runs.rb` (3) | (1.0.14) over Telnet: a run of tells shares one prompt, after it, with no blank lines inside; a reply is prompted at once; a long run still gets a prompt every `prompt_hold`; `prompt_quiet: 0` prompts after every line as before |

