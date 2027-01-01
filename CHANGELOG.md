# Changelog

Each system has its own document in [docs/](docs/README.md), with its design, configuration, measured performance and tests.

## 1.1.4 — Maps and navigation

Maps that draw themselves, an atlas in the browser, routes and automatic travel: [docs/MAPPING.md](docs/MAPPING.md). One mapping system, in pure Ruby, for the text map, the browser, GMCP, the Studio and vehicles. How it was checked, and what was not: [docs/reports/1.1.4-release.md](docs/reports/1.1.4-release.md).

**For players**

- `map` draws rooms with the ways between them, one-way exits, floors above and below, ways into other areas, markers and your route; compact, expanded, or in words (`map text`). Also `map area`, `map world`, `map floor`, `map layer`, `map find`, `map legend`.
- Markers for shops, banks, trainers, stations, lairs and more; your own markers, bookmarks and notes, kept with your character on the server.
- `route <place>` shows the way: short, safe, fast or economical, with what to avoid, its length, time and tolls. `travel <place>` walks it by ordinary moves, stops for a fight or a closed way, gives way to you as soon as you move, and pays tolls only with your word. In a vehicle the autopilot drives it.
- An atlas over the whole browser window (Alt+M): local, area, region, world, transport and territories; floors, layers and spaces; twenty overlays; search; drag, wheel and pinch; the way to a chosen room. The small map is drawn anew, and *Go there* uses `travel`.
- Ferries, trains, lifts and other services with timetables, places and fares, for passengers and, where they allow it, mounts and vehicles.
- Party members, companions, mounts and own vehicles on the map. `map share <marker>` shows a marker of yours to your party, `map share off` hides you from it.
- Help pages: maps, navigation, map places, map levels, transport, web map.

**For builders**

- Map spaces (maps of their own), ten layers, named floors, bounds and scale; `map_space`, `map_layer`, `water_depth`, `current`, `pressure`, `gravity`, `radiation`, `oxygen` on zones, areas and rooms (shown, not simulated). More levels of the world's hierarchy.
- The Studio's map moves many rooms at once, links to a new room in one drag, paints terrain and layers, places markers, copies floors, moves areas, lists ways into other areas, and shows rooms on one place.
- Checks of maps: errors, warnings, and notes for what is unusual but fine. `--check-content --strict` never fails for a note.
- Rooms whose place is taken are drawn beside it. They used to be left out.
- The showcase has a demonstration: Tidegate Harbor, the Undertide, Lantern Isle.

**For packs and clients**

- `map_space`, `map_layer`, `map_marker_type`, `map_marker`, `map_overlay`, `transport_service`, `world_level`; `layer:` of a terrain; zones as data in `content/<pack>/geography.json`; `api.map`; events `map_revealed`, `travel_started`, `travel_paused`, `travel_finished`, `travel_stopped`.
- GMCP `Yami.Map`, for any client that asks. `Room.Info` gains `layer` and `floor`.

**Fixed**

- What a character knows is decided in one place, for every map. Before, a room only passed through in the dark showed its name and ground on the browser's map, and the browser kept the rooms of a house after the right to enter it had ended, until the page was loaded again.
- In the Studio, linking two rooms by dragging did nothing in real browsers: the map did not see on which room the mouse was let go.
- A new room in a draft no longer brings three error messages in the Studio.
- Many background jobs at once held the game loop longer than one slice, and the oldest got nearly all of the time. They now share one slice and take turns.
- When two rooms had the same coordinates and one moved away, the other was missing from the index of coordinates until a restart.
- Looking for tolls remembered every exit it was asked about, without end.

**Upgrading from 1.1.3:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.4-ready.zip`, `update validate 1.1.4`, `update hotboot 1.1.4`. Configuration and data stay as they are, and `update rollback` goes back ([details](docs/MAPPING.md#upgrading-from-113)).

## 1.1.3 — A new web client

The browser client is now a full game interface: [docs/WEB_CLIENT.md](docs/WEB_CLIENT.md). Still pure Ruby, with nothing to build or install. How it was checked, and what was not: [docs/reports/1.1.3-release.md](docs/reports/1.1.3-release.md).

**The client**

- Panels for resources, statistics, effects, equipment, inventory, map, people and things, target, party, companions, mounts and vehicles, quests and proficiencies, techniques and money. Each can be moved, resized, folded or hidden.
- A display for fights: the round and the time to the next, what you are doing and its stage, what is next, reactions, target, a boss's health and phase. Every line of a fight has a sign and a colour for what it is.
- Hotbars with pages, drag and drop, keys, cooldowns, costs and reasons; a map that is explored, searched, marked and walked; communication tabs with unread counts and search; history, completion, aliases and writing several lines; logs that stay in the browser.
- A layout for phones: large labelled bars, a direction pad and swipeable buttons that turn to techniques in a fight; the keyboard hides neither the command line nor the newest text.
- The YamiMUD logo, with a theme of its black, ruby and white, while a game goes by the engine's name; five neutral themes; typefaces served with it (JetBrains Mono, Instrument Sans, Tektur; SIL Open Font License); every colour and font adjustable, settings for each character; screen reader, keyboard, colour vision, contrast and motion options.
- It comes back by itself after a lost connection and sends nothing twice.
- The earlier client is still served, at `/classic`.

**The YamiMUD look everywhere**

- A presentation theme `yamimud`: rooms, help pages, score, fights and every other screen in the logo's black, ruby and white, in Telnet clients as in the browser. It is what `default` means while the game is called YamiMUD. A game with its own name, or a pack's `default: true` theme, stays as it was; `theme classic` brings back the old colours for a player, `presentation.theme: classic` for all.
- A theme can have a `palette`: what the sixteen plain colours look like, so that text written with `{cyan}` follows the theme too. In the web client the game's text takes the colours of whichever theme the player chooses.
- The Studio has the same look and logo, the client's typefaces, and gives an editor the whole width while there is nothing to inspect. Its former theme is called Slate.
- On the score sheet health, stamina and energy have their own colours, as in the HUD. Exits have the theme's.

**Help, in plain words**

- All 140 skills, 21 techniques, the statistics, resources and combat states, and 90 command pages are rewritten in short, plain sentences: what a thing does, what you need and what to type. So are the lines the pages make up themselves.
- A skill's page has "How it increases", worked out from the game's rules: "This skill increases when you hit an opponent with an axe." It used to say "It grows with use" of skills that nothing raised. Those now say so.

**Skills that rise with use** (example pack `skills`)

- New: axes, staffs, whips, thrown weapons and guns; weaponsmithing, armorsmithing, leatherworking, tailoring, jewelcrafting, alchemy, cooking, carpentry and engineering; logging and fishing. Polearms count for Spearmanship, maces for Hammer Mastery.
- Parrying, Blocking, Blacksmithing, Archery and four others had rules but nobody to teach them, so they never began. They begin with the first use.
- Blacksmithing rose with cooking, and Mining with fishing. Each now rises with its own work only.
- Monster Knowledge was tied to an achievement that doesn't exist. It comes with "First Victory".

**For packs:** `web_theme` and `web_client` give a game its look, name and words as checked data; the event `web_actions` adds commands for items.

**In the engine**

- `Yami.UI.*` GMCP messages, only for clients that ask. Other clients see no difference.
- `@4f0c2b91d3aa` in place of a name means exactly one thing (`WebUI::Reference`).
- Settings: the `webclient` section.
- A companion's, achievements' and other panels' data are sent again when a web client reconnects to a character still in the world; they came only with the next change.
- Fetching the page no longer uses up `security.connections_per_minute`.

**Fixed**

- `Char.Login.Credentials` let a client log in over an unencrypted connection with `security.allow_plaintext_login: false`. It is refused, as at the prompt.

**Upgrading from 1.1.2:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.3-ready.zip`, `update validate 1.1.3`, `update hotboot 1.1.3`. Configuration and data stay as they are. A server with its own `websocket.client_file` goes on serving that.

## 1.1.2 — The showcase as a pack of its own, and fair eating

The ready-to-play release: all 24 packs, round-based combat, the Studio (this machine only), updates from local archives and strict content checking are on. How it was checked, and what was not: [docs/reports/1.1.2-release.md](docs/reports/1.1.2-release.md).

**Fixed in the engine**

- Outside rounds mode, several of one action queued in advance skipped its cooldown: only the first had to be ready. Each now has to be when its turn comes.

- Queues of an NPC's next decision and of a resource's next threshold kept every entry that had been replaced until its time came: in long fights they grew, and held on to characters who had left. They are cleared as they grow.
- `feed` with a number far too large for a list failed inside.
- "You need a anvil", "1 members", "There is no contract ." and the like: articles, plurals and missing names are right.
- Two lines said to a whole room gave away the names of people who are known only by their looks.

**Help**

- Every page describes its subject in three lines or more: 390 commands and topics, 140 skills, 21 techniques, the statistics, resources and combat states. Packs add theirs with `help_details` ([docs/HELP.md](docs/HELP.md#descriptions-112)).
- All 140 skills say what they are; none did.

**The demonstration world**

- The rooms and ways that joined the example areas are an optional pack, `showcase` ([docs/SHOWCASE.md](docs/SHOWCASE.md)). The ready-made 1.1.1 had put them into the engine's own packs, which then couldn't be used without each other. Every room and what it does is still there.
- In a fight, `eat` and `drink` are a combat action: prepared, interruptible, with recovery and a cooldown, by the rules of the fight's mode. They were done at once, as often as typed. Out of a fight nothing changed. The item goes only once what it gives has been given.
- The Cafeteria counts a guest's servings wherever they are, and by the hour; they are bound to their guest, can't be sold, and spoil. All of it can be set. Dropping or storing food got around the old limit.
- The Viewing Gallery's `watch` follows the engine's rules of perception and recognition. It named everyone, the hidden and invisible too.
- The newcomer's purse is given once to each new character. Characters from older saves had been given it as well.

**New**

- [docs/PACKS.md](docs/PACKS.md): what each pack needs, held true by a test that checks and boots each.
- For packs: `pack?(:combat)` tells whether another pack is on.
- `config/yamimud.yml`: the `showcase` section; `strict_content` is on.

**Tidied:** the change notes for 1.0.35 and earlier, old release reports and old benchmark output are left out, and version tags are gone from code comments.

**Upgrading from 1.1.0 or 1.1.1:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.2-ready.zip`, `update validate 1.1.2`, `update hotboot 1.1.2`. Your configuration and data stay as they are; the showcase and strict checking come on when you add them to your own configuration.

## 1.1.1 — The engine's part of 1.0.36

What 1.0.36 changed in the engine, without the game it came with.

**Fixed**

- Whoever stood in the world when the server started had none of what they should wear and wield, until killed once and back. They have it from the start, in a world saved before too.
- A technique that only does harm gave its skill no practice; it does when it lands.
- Shops refused an item's full name: `buy bone arrow` and `buy 100 pistol rounds` work. Up to 200 of what stacks in one purchase.
- What a shop has begun to sell since the world was made starts with its stock instead of none. A starting stock above `max_stock` is kept, and a quarter of it comes back each restock.
- `list` at a vehicle dealer said "Nothing for sale". It shows the vehicles, and `buy <vehicle>` works.
- `board training mech` boards it: its last word was taken for a seat. A machine that is switched off says that `start` powers it up.
- In rounds, a technique typed between beats is chosen for the next round and says so; "is already next" names a command that works in every mode (`cancel queue`).

**New**

- A help page for every statistic, resource, skill, technique and combat state: `help <name>`, made from the definitions, with the reader's own numbers. `techniques <name>` shows the same page. [docs/HELP.md](docs/HELP.md#pages-for-everything-in-the-game-1036)
- Basic attacks every round beside techniques, for a rounds mode that asks for them: `basic_attacks`, in a pack's mode or as `combat.basic_attacks`. Off by default. [docs/COMBAT.md](docs/COMBAT.md#basic-attacks-beside-techniques-1036)
- For packs: `presentation_theme ..., default: true`, the look of a game for everyone who chose none; `help_topic ..., reference:`; an action's `does:`; a shop's `delivery`, the room its vehicles wait in.

Better here than in 1.0.36: a statistic's page also knows the rounds mode a server's configuration chose, and every technique of the bundled packs has a line of its own.

**Upgrading from 1.1.0:** `update import YamiMUD-Engine-v1.1.1.zip`, `update validate 1.1.1`, `update hotboot 1.1.1`. The data format and your configuration stay as they are.

## 1.1.0 — The standalone engine

The engine and its 24 bundled packs, without any one game: everything 1.0.1 to 1.0.35 changed in them is here, and Ashen Dominion, developed beside it, is a project of its own.

**Updates from your own machine**

- `update import` stages a release from a folder, `.zip`, `.tar.gz` or `.tar` in the inbox or another approved folder (`deployment.local_sources`). A repository on GitHub is optional and off by default. [How](docs/DEPLOYMENT.md#local-releases)
- ZIP archives are read by the engine itself, with the limits and refusals tarballs have.
- `update rollback` says that the game runs the newer release until the next restart or `copyover`, and that `--hotboot` does both at once.
- `update validate 1.1.0` finds the release called `v1.1.0`.
- Fixed: `update fetch --local` ignored `--sha256`. A checksum now counts, also one lying beside the archive.
- Fixed: a link inside the inbox could lead an import to a folder outside it.
- Fixed: a folder was copied before its size and links were looked at.

**Checks on your own machine**

- `rake validate` replaces the GitHub workflows: syntax, configuration, all packs, references, the suite on both reactors, and the release archives. `rake release` makes the archives. [How](docs/DEVELOPMENT.md#validating-a-release)

**Also fixed**

- **A rollback under the supervisor's sandbox never finished.** The link moved, but the server then tried to write a record only the supervisor may write: `--hotboot` didn't reboot (and once it did, waited forever for a confirmation), nothing was told, and every later update was refused as "still in progress". The supervisor writes it now, and a rollback ends when the older release is healthy.
- A staged release that lacks a pack this server runs says so at once, not only when it is applied.
- `saveall`, `backup` and the scheduled backup could miss what was written on boards and in journals in the last five seconds, and wear from a fight still going on: those systems keep their own files and were not asked. They are now, and one that can't save is reported instead of "Saved."

**Neutral again**

- The defaults of 1.0.0: the example world, the name YamiMUD, coins, no public address, no repository.
- Combat is as in 1.0.0 unless you choose rounds: `combat: { mode: rounds }`.

**Upgrading from 1.0.0:** [the steps](docs/OPERATIONS.md#upgrading-from-100). The data format is the same.
