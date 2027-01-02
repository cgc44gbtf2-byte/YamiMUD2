# frozen_string_literal: true

# A demonstration of triggers, rules, scripts of actions and lasting timers
# (docs/LOGIC.md): six small rooms, the Demonstration Hall. It is optional and
# needs no other pack, and no other pack knows of it. Two triggers and the
# quest are records of the area (world/demohall.json), as a builder writes
# them in the Studio; the rest is here.
#
# Switch it on with "- logic_demo" in game.content_packs. Staff reach it with
# 'goto demohall:hall'. For a way that players can walk, set logic_demo.entrance
# to a room and a direction: "sanctum:garden east".

# -- a compound requirement, used in more than one place ---------------------------------
# The office asks it (world/demohall.json), and so does the attendant.
rule :demo_welcome, name: "Welcome in the office",
                    when: { any: [{ has: "demohall:badge" }, { all: [{ quest: "demohall:demo_round" }, { not: { flag: "demo_barred" } }] }, { permission: "build" }] },
                    why: "a visitor's badge, or having finished A Round of the Rooms"

# -- a locked door with a condition --------------------------------------------------------
# Nobody can turn the wheel without a token. Turning it uses up the token and
# opens the door, both or neither; half a minute later the door locks again.
trigger :demo_wheel_check, name: "The wheel needs a token", on: :before_operate, attach: "item:demohall:wheel",
                           when: { has: "demohall:token" }, refuse: true, failure: "The wheel does not move. It needs a brass token; the press in the machine room makes them."

trigger :demo_wheel, name: "The wheel opens the door", on: :operate, attach: "item:demohall:wheel", priority: 10,
                     when: { exit: "demohall:hall/north", state: "closed" },
                     do: [{ take: "demohall:token" }, { door: "demohall:hall/north", do: "unlock" }, { door: "demohall:hall/north", do: "open" },
                          { timer: "demo_vault_locks", do: "restart" }],
                     success: "The token drops into the slot, and the steel door swings open.", success_others: "The steel door swings open.",
                     failure: "The steel door is open already."

timer :demo_vault_locks, name: "The steel door locks again", after: "30s", times: 1, start: :manual,
                         do: [{ door: "demohall:hall/north", do: "close" }, { door: "demohall:hall/north", do: "lock" },
                              { echo: "The steel door falls shut, and its lock clicks.", room: "demohall:hall" },
                              { echo: "The steel door falls shut, and its lock clicks.", room: "demohall:vault" }]

# -- a mechanism that moves by itself ------------------------------------------------------
action_script :demo_shutter, name: "Move the shutter",
                             do: [{ if: { mechanism: "demohall:shutter", state: "open", room: "demohall:machines" },
                                    then: [{ mechanism: "demohall:shutter", state: "closed", room: "demohall:machines" }],
                                    else: [{ mechanism: "demohall:shutter", state: "open", room: "demohall:machines" }] }]

timer :demo_shutter, name: "The shutter", every: "2m", script: :demo_shutter, downtime: :skip

# -- production that goes on across a restart -----------------------------------------------
# One timer for the press that somebody has started. It is kept when the
# server restarts, and the tokens that were due meanwhile are made afterwards.
trigger :demo_press, name: "The lever of the press", on: :operate, attach: "item:demohall:press", cooldown: 60, cooldown_for: :all,
                     do: [{ timer: "demo_press", do: "start", for: "subject" }],
                     success: "The press starts. It will make three tokens, one every 20 seconds.", success_others: "The press starts."

timer :demo_press, name: "The press makes tokens", every: "20s", times: 3, owner: :entity, start: :manual, downtime: :catch_up, catch_up: 3,
                   do: [{ spawn: "demohall:token", into: "demohall:machines", limit: 10 }, { echo: "The press comes down, and a brass token falls into the tray.", room: "demohall:machines" }]

# -- somebody does something when somebody else arrives --------------------------------------
trigger :demo_greeting, name: "The attendant greets", on: :enter, attach: "npc:demohall:attendant", cooldown: 60,
                        do: [{ if: { rule: "demo_welcome" },
                               then: [{ say: "Welcome back, %{actor}. The office is open to you." }],
                               else: [{ say: "Welcome, %{actor}. Would you like a task? Type 'quest accept round'." }] }]

# -- a quest that changes the world for everybody ---------------------------------------------
trigger :demo_lamps, name: "The lamps of the gallery", on: :quest_completed, attach: "world", when: { event: { quest: "demohall:demo_round" } },
                     do: [{ announce: "All the lamps of the gallery light up, one after the other.", scope: "area:demohall", kind: "quests" },
                          { condition: "demo_lamps", scope: "room:demohall:gallery", value: true, seconds: 300 }]

help_topic :demohall, title: "The Demonstration Hall", summary: "The Demonstration Hall: six rooms that show triggers, rules and timers.", aliases: %w[logic_demo],
                      commands: [["pull lever", "in the machine room: the press makes three tokens"], ["turn wheel", "in the hall: a token opens the steel door for half a minute"],
                                 ["turn valve", "in the glasshouse: mist for a minute"]],
                      examples: [["quest accept round", "in the gallery: the attendant's task"]],
                      text: <<~TEXT
  The Demonstration Hall is a small area that shows what builders can make
  with triggers, rules, scripts and timers. Each room shows one of them.

  Start the press in the machine room and wait for a token. The token opens the
  steel door in the hall. The badge behind it opens the office. The attendant
  in the gallery has a task for you; finish it, and the lamps light up.

  Builders can read how each of them is made: type 'trigger list demo' and
  'timer list demo', or open Triggers & Timers in the Studio.
TEXT

# A way in, if the configuration names one. Made when the server starts, and
# never over an exit that is there already.
on :boot do |event|
  engine = event[:engine]
  from, direction = engine.config["logic_demo.entrance"].to_s.split
  room = from && engine.world.room(from)
  hall = engine.world.room("demohall:hall")
  next unless room && hall

  way = YamiMUD::Directions.normalize(direction.to_s)
  next YamiMUD::Log.warn("logic_demo.entrance: write a room and a direction, like 'sanctum:garden east'") unless YamiMUD::Directions.valid_name?(way)

  engine.world.link(room, way, "demohall:hall") unless room.exits.key?(way)
  engine.world.link(hall, "down", room.id) unless hall.exits.key?("down")
end
