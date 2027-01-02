# Triggers, rules, scripts and timers

*(1.1.9)* How a world reacts: a bell that rings when somebody comes in, a door that opens for some people, a machine that works through the night. Packs write these in Ruby, builders write the same things as data, and neither needs a class or a command of its own for it. Every event, condition, value and action there is: [Logic Reference](reference/LOGIC_REFERENCE.md). Whole files to start from: [examples/logic_dsl.rb](../examples/logic_dsl.rb) for a pack, [examples/harbor_records.yaml](../examples/harbor_records.yaml) for builders.

- [The four kinds](#the-four-kinds)
- [Triggers](#triggers)
- [Conditions](#conditions)
- [Rules](#rules)
- [Actions](#actions)
- [Scripts](#scripts)
- [Timers](#timers)
- [As a builder](#as-a-builder)
- [From Ruby](#from-ruby)
- [Validation](#validation)
- [Following what happens](#following-what-happens)
- [Limits and safety](#limits-and-safety)
- [Measured](#measured)
- [The demonstration](#the-demonstration)
- [What it does not do](#what-it-does-not-do)

## The four kinds

| Kind | What it is |
|---|---|
| `trigger` | when something happens at a place or a thing, and a condition holds, do something |
| `rule` | a condition with a name, to be used in many places |
| `action_script` | a list of actions with a name |
| `timer` | do something after a while, or again and again; it is kept across a restart |

They use what the engine has already: its events, its doors and mechanisms, its economy, its quests. None of them is a second system beside those.

## Triggers

In a content pack:

```ruby
trigger :porch_bell, on: :enter, attach: "room:mill:porch",
                     do: [{ echo: "A bell rings inside.", room: "mill:hall" }], cooldown: 30

trigger :mill_gate, on: :before_move, attach: "exit:mill:porch/north",
                    when: { any: [{ has: "mill:key" }, { faction: "millers", min: 100 }] },
                    refuse: true, failure: "The gate stays shut. It opens for the millers."
```

The same two as records of the area `mill`, as the Studio and the files keep them:

```json
{"trigger": {
  "porch_bell": {"on": "enter", "attach": ["room:mill:porch"], "cooldown": 30,
                 "do": [{"echo": "A bell rings inside.", "room": "mill:hall"}]},
  "mill_gate": {"on": "before_move", "attach": ["exit:mill:porch/north"], "refuse": true,
                "when": {"any": [{"has": "mill:key"}, {"faction": "millers", "min": 100}]},
                "failure": "The gate stays shut. It opens for the millers."}
}}
```

**Where it is.** `attach` names up to 20 places: a room, an exit, an area, a zone, NPCs, items, vehicles or mechanisms of a prototype (`npc:mill:miller`) or all of a kind (`npc:*`), companions, structures, properties, territories, deposits, every player (`player:*`), or `world`. A trigger without `attach` is at nothing until a thing names it: a room, item or NPC with the property `triggers: ["bell"]`, or `trigger hang <thing> bell`.

**Before and after.** An event that begins with `before_` comes before the thing happens. With `refuse: true` a condition that does not hold refuses it, and `failure` is what the player is told; the action `cancel` refuses it too. The engine and the packs are asked first, triggers after them. Use a *before* trigger to decide, and the event after it to act: what a *before* trigger has done is not taken back when something later refuses.

**Who sets it off.** Players, unless `who` says `npcs` or `anyone`.

**Who is who.** Each event has roles. The *actor* does it. The *subject* is what the trigger is at: the room, the thing, the NPC. The *target* is who or what it is done to. Some events (`enter`, `leave`, `say`, `door`, `fight`, `defeat`, `death`...) can also be at NPCs and things that are only there and see it: a trigger `on: :enter, attach: "npc:mill:miller"` runs for every miller in the room somebody enters, with the miller as its subject.

**In which order.** Higher `priority` first, then by name. The action `stop` ends a run and keeps the triggers after it from running.

**How often.** `cooldown` in seconds and `limit` count for each player by themselves, or for all together with `cooldown_for: "all"` and `limit_for: "all"`. `once` is a limit of one. `chance` is percent. The counts are kept with the character, so a reward given once is given once, also after a restart.

**What they are told.** `success` and `success_others` when it ran, `failure` and `failure_others` when the condition does not hold or an action refused. In every text `%{actor}`, `%{subject}`, `%{target}`, `%{item}`, `%{room}` and `%{event.<value>}` stand for names and values. What players typed is shown as they typed it, never read as color codes.

## Conditions

An object, a list of them, or `true` and `false`. An object with several keys asks all of them.

```json
{"all": [{"stat": "strength", "min": 20},
         {"any": [{"title": "pathfinder"}, {"skill": "navigation", "min": 200}]},
         {"not": {"weather": "storm"}}]}
```

- `all`, `any` and `not` may be nested, 8 deep. A condition that is nested deeper, asks for a rule that does not exist or runs in a circle never holds, and neither does the `not` of it.
- `compare` compares two values: `{"compare": ["stat.agility", ">=", 20]}`, `{"compare": ["time.hour", "in", [22, 23, 0]]}`, `{"compare": ["event.direction", "=", "north"]}`.
- `target`, `subject`, `actor` and `item` ask something of somebody else in the same event: `{"subject": {"flag": "hungry"}}`.
- `event` asks what the event says: `{"event": {"quest": "town:old_well"}}`.
- `{"mechanism": "mill:lever", "state": "down", "room": "mill:loft"}` asks for a mechanism in another room.

They are the engine's own conditions, and every one of them works wherever the engine takes a condition: recipes, techniques, doors, services, territories and so on. All keys: [Conditions](reference/LOGIC_REFERENCE.md#conditions). All values: [Values](reference/LOGIC_REFERENCE.md#values).

## Rules

```ruby
rule :trusted_guest, when: { any: [{ flag: "member" }, { faction: "guild", min: 100 }] }, why: "being a member of the guild"
```

Then `{"rule": "trusted_guest"}` is a condition like any other. `why` is what a player is told is missing. Rules may use rules. An area's own rule is asked for by its plain name inside that area and as `mill:trusted_guest` elsewhere.

## Actions

A list of objects. The first known key says what is done; other keys beside it say how.

```json
[{"take": "mill:token"},
 {"door": "mill:porch/north", "do": "unlock"},
 {"door": "mill:porch/north", "do": "open"},
 {"tell": "The gate swings open.", "when": {"not": {"flag": "blind"}}},
 {"if": {"phase": "night"}, "then": [{"spawn": "mill:bat", "limit": 3}], "else": [{"echo": "Dust dances in the light."}]}]
```

**All or nothing.** First every action is checked: does it exist, can they pay, is there room? Then all of them run as one unit of the economy. If one fails, money, items, flags, values, doors and what else the ones before it changed go back. Texts, and whatever leads to another run, come last, so nobody is told of something that did not happen.

Every action and what may stand beside it: [Actions](reference/LOGIC_REFERENCE.md#actions). Each calls the service that a command or a pack would call, so statistics, permissions, ledgers and events are the same.

## Scripts

```ruby
action_script :open_up, do: [{ door: "mill:porch/north", do: "open" }, { echo: "The gate opens." }]
trigger :porter, on: :say, attach: "npc:mill:porter", when: { event: { text: "open" } }, do: [{ script: "open_up" }]
timer :morning, every: "1d", script: :open_up
```

A script may have a `when` and an `else`. Scripts may run scripts, 8 deep.

## Timers

```ruby
timer :press, every: "20s", times: 3, owner: :entity, start: :manual, downtime: :catch_up, catch_up: 3,
              do: [{ spawn: "mill:token", into: "mill:works", limit: 10 }]
trigger :lever, on: :operate, attach: "item:mill:press", do: [{ timer: "press", do: "start", for: "subject" }]
```

- **When.** `every` (30s, 10m, 2h, 1d), `after` for the first time or for once, or `at` for a moment (`2027-06-01T12:00:00Z`). `times` ends it after so many runs.
- **Whose.** A timer belongs to the world, or to the area or zone whose record it is. With `owner: "entity"` each thing or player has one of its own, started by an action. Those of a thing that is destroyed go with it; those of a player who leaves wait for them.
- **Once only.** A timer has one name, so starting it twice does not run it twice. The next time is set before a run begins, so a run that fails in the middle is not had again.
- **While the server is down** (`downtime`):

| | |
|---|---|
| `pause` | unless given: time stood still; 40 seconds left are 40 seconds left |
| `resume` | time went on; what was due runs once, now |
| `skip` | time went on; what was missed is left out, and the next run keeps the rhythm |
| `catch_up` | what was missed is made up for, at most `catch_up` runs (10), one after the other |

They are kept in `<data>/logic/state.json`: names of definitions and numbers, never code. They go on after a hot reboot, a restart and a reload of their pack. After a crash they go on from what was last written. When a definition is taken away, its timers end; when `every` changes, they go by the new one.

The timers of combat, effects, respawns and of packs (`api.after`, `api.every`) are as they were, and are not kept. So is the work of the world's own clock; a trigger can wait for it with `hour`, `day_phase`, `season` and `weather`.

## As a builder

Everything is under **Triggers & Timers** in the [Studio](STUDIO.md#triggers-and-timers), with lists to choose from. In the game:

| Command | |
|---|---|
| `recedit trigger bell create`, `recedit trigger bell set on enter` | writes one into your area's draft (also `rule`, `action_script`, `timer`) |
| `trigger list [<words>]`, `trigger show <name>`, `trigger at [<thing>]` | what there is, and what is tied to this place or thing |
| `trigger why <name> [<who>]` | each part of its condition, and whether it holds |
| `trigger test <name> [<target>]`, `script test <name>` | what it would do; nothing of it happens |
| `trigger log [<name>]`, `trigger trace <name>` | the last runs; being told of each as it happens |
| `trigger enable <name>`, `disable`, `reset` | switch it, and forget its counts |
| `trigger hang <thing> <name>`, `unhang` | tie one without places of its own to a thing |
| `trigger events`, `actions`, `conditions` | what there is to choose from |
| `rule test <name> [<who>]` | ask a rule about somebody |
| `timer list`, `show`, `start`, `stop`, `restart`, `suspend`, `resume`, `clean` | the timers that run |
| `script run <name> [<target>]` | do it, now |

Records are part of the draft of an area: nothing runs until the area is published, and a published mistake goes back with `revision`.

**How far a record reaches.** An area's record can be at things of its own area only, and the actions that change the world (`door`, `move`, `mechanism`, `condition`, `announce`, `spawn`, `progress`) reach only into its own area. A zone's record reaches as far as the zone, with every area and zone in it. Neither can destroy what a player holds or owns, unless it is an unbound thing of its own area, such as a token; nor stop a timer or switch a trigger that is not its own. Actions that reach further (`weather`, `skill_xp`, and those a pack marks so) are for global records, which administrators write, and for packs. Values that the engine keeps with a character cannot be `set`.

## From Ruby

A content pack may add a block; it is trusted code like the rest of the pack, and runs in the same unit as the actions.

```ruby
trigger :counter, on: :enter, attach: "room:mill:hall" do |run, api|
  api.tell(run.actor, "You have been here #{run.data['trigger_count']} times.")
end

# an action that builders may then use by its name: {"confetti": 3}
trigger_action :confetti, doc: "throws confetti", args: :number do |run, value, api|
  api.broadcast(run.room, "Confetti! " * value.to_i)
end
```

`run` has `actor`, `subject`, `target`, `item`, `room`, `data` and `event`. The [script API](reference/API_REFERENCE.md#script-api) that every hook receives has the same services by themselves *(1.1.9)*:

| | |
|---|---|
| `act(list, ...)`, `run_script(id, ...)` | run a list of actions or a script, all or nothing |
| `rule?(condition, who)`, `rule_check(condition, who)` | ask a condition or a rule; the second says why not |
| `start_timer`, `restart_timer`, `stop_timer`, `suspend_timer`, `resume_timer`, `timer_state` | timers that are kept |
| `publish_event(name, ...)` | an event of the game's own (`custom:<name>`) |
| `enable_trigger(id, on)` | switch a trigger |
| `move_to`, `give_item`, `take_item`, `door`, `change_resource`, `heal`, `hurt`, `apply_state`, `clear_state`, `use_ability`, `clear_condition`, `start_dialogue`, `quest`, `entity`, `things_in` | single operations |
| `tell`, `broadcast` with `kind:` and `priority:` | say what kind of message it is ([PRESENTATION.md](PRESENTATION.md#kinds-of-messages)) |

An operation that cannot be done raises `ValidationError` with a reason a player can read.

## Validation

Definitions are checked when they are written, by the Studio, by `recedit`, when an area is published, when a file is imported, when a pack is loaded and by `bin/yamimud --check-content`:

- **errors** keep a definition out: an unknown event, field or action, a condition that is no condition, a place outside the area, rules or scripts that lead back to themselves;
- **warnings** name what leads nowhere: a room, way, prototype, quest, rule, script, timer or trigger that does not exist, conditions that nobody knows, and conditions that contradict themselves (a minimum above a maximum, two seasons at once, something asked for and ruled out);
- **notes** name triggers that are at no place.

In the game a record is written one field after the other. What it still lacks is said each time ("Not finished: a trigger needs something to do"); until it is whole it is kept, listed as not finished, and does nothing.

## Following what happens

`trigger list` and the Studio count how often each ran, failed and how long it took. `trigger log` keeps the last 500 runs with what came of them: ran, condition not met, refused it, cooling down, used up, taken back, failed, already running, too often, too deep. What players say is not in it. `engine events` has [the events themselves](OPERATIONS.md#diagnostics).

## Limits and safety

Builders choose from lists. Nothing they enter is ever evaluated as Ruby, and no action reaches files, the network, the system or an account.

| Limit | |
|---|---|
| 50 actions in a list, nested 6 deep | when it is written |
| `logic.max_actions` (200) | actions that one thing that happens may set off, all together |
| 8 deep | triggers that set off triggers, scripts that run scripts |
| a trigger that is running for something does not start again for it | so a room cannot ring itself for ever |
| 200 runs of one trigger in a second | the rest are left out |
| 10 failures one after the other | the trigger is switched off and named in the list and the log; `trigger enable` switches it on again |
| 5 failures one after the other | a timer is suspended; `timer resume` |
| `logic.max_timers` (10,000), 20 for one thing or player | timers at one time |
| `scripts.max_seconds` and the other limits of `scripts` | code blocks of packs, as for every hook |

`logic.enabled: false` switches all of it off: triggers don't run, and timers wait.

Without triggers on an event the engine does nothing for it, and a trigger costs only where it is: what happens is looked up by its place.

## Measured

`ruby bench/logic.rb`, 2 processors, Ruby 3.3.6, every pack loaded; the median of 2,000 runs.

| What | |
|---|---|
| a step from one room to another, no trigger on it | 127 µs |
| the same with 2,000 triggers in other rooms | 133 µs |
| with one trigger that acts on every second step | 153 µs |
| with ten triggers that act on every second step | 258 µs |
| a condition with one statistic; a rule of two parts; ten parts, three deep | 3 µs; 14 µs; 18 µs |
| a list of three actions, all or nothing | 44 µs |
| putting 2,000 triggers and 1,000 timers in order again after a definition has changed | about 45 ms |

## The demonstration

The optional pack `content/logic_demo` has six small rooms, the Demonstration Hall. It needs no other pack and no other pack knows of it. To switch it on, add `- logic_demo` to `game.content_packs` and restart; then `goto demohall:hall`. For a way that players can walk, set `logic_demo.entrance: "sanctum:garden east"` (a room and a direction).

| Where | What it shows |
|---|---|
| the hall, the steel door | a locked door with a condition: turning the wheel uses up a token, and the door locks again by itself |
| the office | a room with controlled access: a *before* trigger that refuses, as an area's record |
| the office and the attendant | one compound rule, used in two places |
| the machine room, the shutter | a mechanism moved by a timer |
| the machine room, the press | production that goes on after a restart |
| the glasshouse | a condition of a place that ends by itself |
| the gallery, the attendant | an NPC that does something when somebody arrives |
| the gallery, the lamps | a quest that changes the world for everybody |

The quest and three triggers are records in `world/demohall.json`; the rest is in `pack.rb`. `test/unit/test_logic_demo.rb` plays through all of it.

## What it does not do

- There is no language to write loops or variables in. Values of a character or a thing (`set`) and scripts do the small things; more than that is a content pack's work.
- What a *before* trigger did is not taken back when something after it refuses.
- Timers run on the game loop, in the order they are due. They are exact to the server's pulse (`server.pulse`), not to the millisecond.
- After a crash, timers go on from what the server last wrote to the disk, which is seconds old. A run within those seconds may be had again.

Some of the ideas (triggers on everything, timers that are kept, looking into the running engine) come from [TeensyMUD](https://github.com/cgc44gbtf2-byte/teensymud-rep), a Ruby MUD server. No code of it is used here.
