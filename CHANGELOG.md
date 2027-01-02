# Changelog

Each system has its own document in [docs/](docs/README.md), with its design, configuration, measured performance and tests.

## 1.1.9 — Triggers, rules and lasting timers

A world can react without code: builders choose from lists what happens when, and packs write the same in Ruby. Beside that, staff can look into the running engine, take content out of one game and into another, and reload parts of a pack. Nothing of it changes a world that does not use it. How it was checked, with the limits: [docs/reports/1.1.9-release.md](docs/reports/1.1.9-release.md).

**Triggers, rules, scripts and timers** ([docs/LOGIC.md](docs/LOGIC.md))

- **Triggers** on 71 events, at rooms, exits, areas, zones, NPCs, things, vehicles, companions, mechanisms, structures, properties, territories, deposits, every player or the world. Those that come before something happens can refuse it. Priority, conditions, cooldowns, limits for each player or for all, chance, and words for success and failure. DSL: `trigger`.
- **Rules**: conditions with a name, used wherever the engine takes a condition. Conditions have more to ask: `any`, `all` and `not` nested, `compare` of two values, belongings, money, places, companions, vehicles, property and territory, mechanisms, doors, weather, season, and what the event says. DSL: `rule`.
- **Actions**, about 40 of them, chosen from a list; a list of them happens all together or not at all, also when the last one fails. Lists with a name are scripts. DSL: `action_script`, and `trigger_action` for an action of a pack's own.
- **Timers that are kept** across a restart, a hot reboot and a reload, of the world, an area, a zone or each thing and player, with four ways to treat the time the server was down. DSL: `timer`. All other timers are as they were.
- Commands for builders: `trigger`, `rule`, `script`, `timer`. Records are part of an area's draft, as everything else is.
- The script API has the same services: `act`, `run_script`, `rule?`, `rule_check`, `start_timer` and its companions, `give_item`, `take_item`, `door`, `heal`, `hurt`, `apply_state`, `move_to`, `quest`, `publish_event` and more.
- An optional pack, `logic_demo`, shows each of them in six small rooms. It is not switched on.

**Looking into the engine** ([docs/OPERATIONS.md](docs/OPERATIONS.md#diagnostics))

- `engine` with `health`, `memory`, `objects`, `timers`, `events`, `storage`, `network`, `snapshot`, `compare` and `diagnostics`, for administrators. Handlers of events can be timed and events followed for a while; a handler that was switched off after failures is listed and can be switched on again.
- `engine network` shows what each client agreed on, what waits for it and what was wrong with what it sent, and can follow negotiation. What people write, passwords and tokens are never shown.

**Content as files** ([docs/EXCHANGE.md](docs/EXCHANGE.md))

- `content export`, `preview`, `import` and `undo`: areas, zones, single rooms and prototypes, records of every kind, or what a pack has, as JSON or YAML. A preview checks everything and shows conflicts first; areas can get another name; an import is all or nothing, and can be taken back. No accounts, characters or possessions are ever in a file.

**Reloading a part of a pack** ([docs/CONTENT_PACKS.md](docs/CONTENT_PACKS.md#reloading-a-part))

- `reload <pack> check triggers commands` shows what would change, and without `check` does it. Sixteen parts can be reloaded by themselves; what cannot is said.

**Kinds of messages** ([docs/PRESENTATION.md](docs/PRESENTATION.md#kinds-of-messages))

- Every message is of one of 19 kinds, and packs can add more (`message_category`). `messages` hides kinds one does not want or names them for a screen reader; the web client has the same in its settings. Answers and warnings are always shown. Clients that declare `Yami.Message` are told the kind. Telnet stays one stream, in order.

**The Studio** ([docs/STUDIO.md](docs/STUDIO.md#triggers-and-timers))

- Three pages: **Triggers & Timers** with an editor for conditions and actions, a preview that changes nothing and what ran last; **Content Exchange**, also with what uses a thing; **Engine**.

**Settings**: `logic.enabled`, `logic.max_actions`, `logic.max_timers`, `presentation.message_colors`, and `logic_demo.entrance`, read only by that pack. All have defaults.

**New events**: `before_transfer` (can be refused), `examined`, `logic_timer`, `custom_event`, `content_imported`, `content_reloaded`.

**Fixed**

- **Fights kept people in memory.** An NPC that stays where it is remembered whom it had parried, and the record of a fight everybody who was ever part of it, for as long as the fight went on or could be taken up again: whoever fought a training dummy and left stayed in memory with it. So did whoever left the game while sitting, on the way to another room, or with an effect or a state that lasts for hours. A long run with 24 players found it: 372 characters after 25 minutes. Now it is none. What somebody who left had done in a fight still counts towards the whole, as before: the others' parts of a reward do not change.
- A seat stayed taken when somebody left the game while sitting on it, until the server was restarted: "There is no room on the bench."
- Asking for a room by coordinates in a map space that does not exist kept a little memory for each such name.

Some of the ideas come from [TeensyMUD](https://github.com/cgc44gbtf2-byte/teensymud-rep); none of its code is used.

**Upgrading from 1.1.3 to 1.1.8:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.9-ready.zip`, `update validate 1.1.9`, `update hotboot 1.1.9`. Configuration and data stay as they are.

## 1.1.8 — Hardening

The engine was searched for what grows without end, and every door of it was given broken and hostile input while others played. What was found is corrected. How it was done, with the measurements: [docs/reports/1.1.8-release.md](docs/reports/1.1.8-release.md).

**Security**

- **The Studio's port could be used to shut the game down.** A request with a length below zero failed inside the game's own loop, and fifty of them in ten seconds were taken for a server that no longer works. No account was needed, only a way to the port. Whoever has the Studio switched on should update. (It is off unless switched on, and listens on the machine itself unless told otherwise.)
- **One address could slow the game for everybody** by sending as fast as it can: with 15 connections, a command of anybody else took up to 4 seconds. A client may now send 16 KB a second for long and 128 KB at once (`network.max_input_rate`); who sends more is disconnected. Messages of clients (GMCP, MSDP) are limited to 50 a second, 500 at once.
- Behind a proxy (`websocket.trusted_proxies`) a player could give another address than their own and so avoid the limits on failed sign-ins. The address is now the one the nearest trusted proxy saw. And players who come through a proxy are counted one by one, not all as the proxy.
- An IPv6 address counts as its network (/64) for all limits. One line has more addresses there than could ever be blocked one by one.
- Passwords sent as messages (`Char.Login.Credentials`) did not wait for the answer to the one before: hundreds could be given to the password check at once. One at a time now.
- What somebody sends as a name can no longer look like an entry of its own in the log, or write codes to the terminal of who reads it. The same goes for what a client says it is, which staff see.
- When the server is full, whoever has been connected longest without signing in (and longer than half a minute) makes way. Connections that are only held open kept everybody out.

**Memory and disk**

- Every visit with the web client, or another client that takes GMCP, stayed in memory until the server was restarted: the connection, the session and the character as it was. Now nothing of a visit is left. Once a minute the engine goes through what its systems noted about people, connections and things that are gone.
- Ships that come and go left notes about their rooms with maps, resources and construction. Turning or charging for a jump kept a vessel that had been destroyed.
- Names that failed to sign in were counted forever. They are forgotten a day after the last failure, and at most 20,000 are kept.
- The log file grew forever. It starts anew at 50 MB, and five older ones are kept (`logging.max_mb`, `logging.keep`). The audit file is never cut.
- Every simulation and preview of a fight in the Studio left a folder of about 1 MB in the system's folder for temporary files. Those of earlier versions can be deleted while the server is stopped: `rm -rf /tmp/yamimud-sim*`.

**Fixed**

- `install <component>` aboard a vehicle failed with an internal error whenever it had more than one word, also with a slot, as its own help says to use it.
- The game could stand still when the Studio's fight preview was busy and more was asked of it. It never waits for the preview now. A preview is stopped after 30 seconds, a simulation after half an hour, and whoever asked is told.
- `help` with hundreds of words took half a second, during which nobody else was served; `perform` and a line that is no command took a tenth. All take a few milliseconds. Searching the help is about twice as fast.
- An error while one player's prompt is made, or in a request to the Studio or the metrics page, ends there. It was counted as an error of the whole game.
- A Studio sign-in whose body is not an object is answered with 400, not 500.

**Upgrading from 1.1.3 to 1.1.7:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.8-ready.zip`, `update validate 1.1.8`, `update hotboot 1.1.8`. Configuration and data stay as they are; the three new settings have defaults.

## 1.1.7 — Real browsers

The web client and the Studio were tried in real Firefox, real Safari and on telephones, against a real server. What that found is corrected here, and one more point from the review of 1.1.6. How it was checked: [docs/reports/1.1.7-release.md](docs/reports/1.1.7-release.md).

**Fixed**

- *Web client: questions were hidden.* Whatever asks something other than the game's own prompt was not shown in the browser: the questions when one makes an account, a new password, the lines of an editor, a conversation's choices. One could only guess that an answer was waited for. They are ordinary lines now.
- *iPad and other tablets.* The page was enlarged when one touched the command line, because its text was 15 px. Safari does that with anything under 16.
- *Studio map.* In an area whose rooms have no coordinates, a room that was dragged seemed to come back: the others were laid out around it again. They now keep the places where the map shows them, in the same step, which *Undo* takes back as one. A place where such a room is shown counts as taken.
- On telephones and tablets the buttons at the top were 33 px high. They are 36 now.
- Apple's browsers drew some symbols of maps and of the Studio's menu as colored pictures.
- `jump` listed places that no vehicle may enter (`no_vehicles`, `no_entry`, `no_teleport` on a room, its area or a zone above), and then refused them. The list and the jump now ask the same.

**For developers**

- `test/webclient/real.rb` walks through the game and the Studio in the browsers people have: Firefox, Safari, Chrome, an iPhone, an iPad, Android ([how](docs/WEB_CLIENT.md#browsers)). It needs only the browser and its driver.
- `.github/workflows/browsers.yml` runs that on GitHub's machines, when somebody starts it. Nothing in the engine, its tests, its releases or its updates needs it.

**Upgrading from 1.1.3 to 1.1.6:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.7-ready.zip`, `update validate 1.1.7`, `update hotboot 1.1.7`. Configuration and data stay as they are. Browsers that are open take the new client when their page is loaded again.

## 1.1.6 — Range and pumps

Corrections to drives and pumps that a review of 1.1.5 asked for. How they were checked: [docs/reports/1.1.6-release.md](docs/reports/1.1.6-release.md).

**Fixed**

- *Range.* A drive with a range, such as the warp drive, took a vessel to any place it knew when one of the two rooms had no coordinates or was on another map. It now refuses, and says why: too far, and by how much; no position on the map; on another map. It is asked again when the drive has charged. A jump that is refused or fails costs no energy and no time to cool down.
- A pack can have distances measured otherwise: `distance: :exits` counts moves through exits, `distance: :map_or_any` lets places through whose distance is not known ([how](docs/ENVIRONMENTS.md#long-ways)).
- `level`, which keeps a drive within one galaxy or the like, let it through when neither place belonged to any.
- A drive without `to` could take a ship into another vehicle, even into its own bridge.
- *Pumps.* Without any power in `life_support` the pumps of a running vessel worked at full strength, faster than with a little. Now nothing in is nothing out. `vehicle` and `pumps on` say so when that is the reason.
- A power system whose own default gives `life_support` nothing ran it as if it had its full share.
- A quest that can be taken again in an hour said "in 60 minute(s)" for its first minute.

**Upgrading from 1.1.3, 1.1.4 or 1.1.5:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.6-ready.zip`, `update validate 1.1.6`, `update hotboot 1.1.6`. Configuration and data stay as they are. Coming from 1.1.4 or earlier, read about 1.1.5 below as well.

## 1.1.5 — Water, air and space

Four new packs and one framework under them: people swim, dive, fly and float without weight; boats, submarines, aircraft and spacecraft go where cars do not; and places do something to whoever is not prepared. [docs/ENVIRONMENTS.md](docs/ENVIRONMENTS.md). Pure Ruby, no new service, and nothing changes in a game that does not use it. With it come the corrections to maps and navigation that a review of 1.1.4 asked for. How it was checked, and what was not: [docs/reports/1.1.5-release.md](docs/reports/1.1.5-release.md).

**For players**

- *Water.* `swim`, `dive`, `surface`, `float`, `sink`, `depth`, `water`. Breath that runs out, tanks and rebreathers, cold and pressure, currents that carry one off, equipment that floats or pulls down, a slow way up and a fast one.
- *Air.* Wings, hang gliders, flying mounts and spells; falls and parachutes; heights where the air gets thin; wind.
- *Space.* Orbits, a station, asteroids, a derelict ship, a moon. Weightlessness, thrusters, magnetic boots, tethers and suits.
- *Vessels.* Rafts, boats under oars and sail, launches, freighters, submarines, planes, gliders, helicopters, airships, shuttles, freighters and tugs. Hulls that leak, compartments with doors to shut, pumps, ballast, anchors, sinking, wrecks to dive to and to raise; life support, airlocks, shields, jump drives.
- *Fights* under water, on the sea, in the air and in space, in all six modes: harpoons, torpedoes, missiles, lasers; guns that point one way; target locks that need no light; `gun <target> at engine`; decoys and defense lasers.
- `environment` tells what a place is like and what it does, `gait` how one moves. 22 proficiencies with trainers. Otters, hawks and drones as companions, each with limits of its own.
- Three areas to try it: Saltmere, Skyfield, the Starport, from the Hall of Lands.
- The web client has a panel *Surroundings* and shows a vessel's state; both appear only where there is something to say. Seven more overlays on maps. Routes go only where the traveler can go.
- 15 new help pages.
- `policies` (or `rules`) shows YamiMUD's [policies and terms of service](docs/POLICIES.md), section by section; at the sign-in prompt too, for somebody who has no account yet. A game with its own name has its own file ([how](docs/OPERATIONS.md#configuration)).
- `wizlist` lists the staff: name and position. It is made from the roles accounts have now: whoever is promoted, demoted or banned is there or gone at once.
- The greeting shows the YamiMUD logo in text, with the version and how many are online. `who` is headed by the game's name and says how many of those online are staff. A game with a name of its own has that instead of the logo.

**License**

- [LICENSE](LICENSE) is now the YamiMUD Proprietary Software License, Version 1.0. YamiMUD stays private and all rights stay with LaWaylon Battles (Yami).

**For builders**

- Places: `atmosphere`, `wind`, `waves`, `humidity`, `toxicity`, `corrosion`, `salinity`, `turbidity` beside the attributes of 1.1.4, all inherited.
- Definitions: `environment_type`, `atmosphere`, `gravity_profile`, `movement_capability`, `exposure`, `environment_trait`, `hull_profile`, `life_support_system`, `vehicle_drive`, `combat_environment`, `environment_policy`.
- Any requirement of the game can ask for `medium`, `environment`, `gravity`, `pressure`, `depth`, `altitude`, `capability`, `transformation`, `combat_state`, `aboard`. Blueprints ask it of their site. Extraction has gases, liquids and frozen volatiles.
- The Studio tab *Water, Air & Space*: definitions, places, equipment and vessels, a preview, and what goes on now.
- Validation of all of it, in the game, the Studio and `--check-content`.

**For existing worlds**

- The new packs are off until you add them to `game.content_packs`. When you do, the areas you have stay as they are: `environment areas` lists them and switches single ones on ([older areas](docs/ENVIRONMENTS.md#older-areas)).
- Every mechanic has a switch, and `environments.severity` says how far a place may go: warnings, weaknesses, damage, death.

**For packs and clients**

- `api.environs`; 36 events, among them `exposure_started`, `hull_breached`, `vessel_sinking`, `vessel_sunk`, `drive_jumped`. GMCP `Char.Environment`, and `environment` in `Char.Vehicle`.
- `vehicle_throttled`, `vehicle_shield_hit`; `vehicle_departing` carries `ordered_by`; `vehicle_route_failed` carries `navigator` and `journey` and can be cancelled by a handler that finds another way.

**Fixed: maps and navigation**

- *Going back to 1.1.3.* Editing an area, zone or terrain while 1.1.3 ran lost its layers, map spaces, depths and the other attributes that came with 1.1.4. They are now also saved where 1.1.3 keeps them, and come back with the update forward. The first save after this update writes that copy for the whole world ([details](docs/MAPPING.md#upgrading-from-113)).
- *Services in routes.* A route asked only whether a service takes travelers on foot, on a mount or in a vehicle. It now asks everything that boarding asks: passes, flags, time, season, weather. A service that would refuse is left out, and when there is no other way the answer says what it wants, in words.
- *Vehicles on their way.* The autopilot had directions only, and drove through an exit wherever it had come to lead. It now knows which room each step is to reach. Before every step, and again when the step is complete, it checks that the exit still leads there and that the room is still on the map of the player who sent it. If not, it looks for another way, only over places they know, or stops and says why.
- With `pay`, `route` could offer a way that cost more than the traveler carried. Such ways are left out, and a cheaper one is tried.
- `travel` waits for the next ferry when this one is full. It used to stop there.
- On a journey by `travel` in a borrowed vehicle, tolls were taken from the vehicle's owner, and a service asked the vehicle for its conditions. Both are now the traveler's.
- A vehicle that was taken somewhere else while it drove by itself stood there with its autopilot on, for good. It now looks for a way from there, or stops.
- The autopilot could say "has arrived" in a room that was not its goal.
- `route` for a vehicle that tows another looks at both.
- Rooms that players build are on the map they were built on.

**Fixed: vehicles and combat**

- *Shields did nothing.* Machines had the resource, and its help page said that it takes the damage before the hull, but every hit went to the hull. Now it does what the page says ([VEHICLES.md](docs/VEHICLES.md#combat)). A vehicle of yours with the resource `shield` stands more than before; `vehicle_policy shield: { resource: false }` keeps the old behavior.
- A mounted weapon fired the projectile of the action, not its own, so that cannons shot arrows in the text and by the numbers of arrows.
- A crew could not aim at night or in fog, whatever its sensors showed. A locked target needs no light.
- `pilot <name>` and the like did not find the vehicle one was inside when it was dark outside.
- A lamp gave no light in places darker than night, such as a dark forest at midnight.

**Fixed: Firefox, DuckDuckGo and iPhones**

- In Firefox nothing could be dragged that is a button: techniques and items to the hotbar, slots, panels by their titles. Dragging no longer uses the browser's own way and is the same everywhere; `Esc` lets go.
- On iPhones the page was enlarged whenever a field with small text was touched, and text was selected while dragging in the Studio's map.
- In Firefox a sign-in button could stay gray after a reload.
- The Studio's inspector could not be hidden in Firefox before 121.
- [How each browser was checked](docs/WEB_CLIENT.md#browsers), and how to run the tests in Firefox and WebKit.

**Fixed: installing and updates**

- [Installing on a fresh server](docs/INSTALL.md): the whole way from an empty Ubuntu or Debian machine, with a service that starts the game by itself.
- A reserved account name, such as Yami, was refused with the rule for names, which it keeps. It is now called reserved.
- `bin/yamimud-supervisor --help` registered a release and started a server. It shows its options now.
- `update rollback` to a version that lacks a content pack named in the configuration cut everybody off, because that version does not start with it. It is refused now, with the names of the packs.

**Upgrading from 1.1.3 or 1.1.4:** put this archive in `deployment/engine/inbox`, then `update import YamiMUD-1.1.5-ready.zip`, `update validate 1.1.5`, `update hotboot 1.1.5`. Configuration and data stay as they are, and `update rollback` goes back ([details](docs/ENVIRONMENTS.md#upgrading)).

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
