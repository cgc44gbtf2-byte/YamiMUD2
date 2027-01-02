# frozen_string_literal: true

# Triggers, rules, scripts of actions and lasting timers (1.1.9): a tour of
# the DSL. THIS FILE IS NOT LOADED BY THE ENGINE; test/unit/test_logic.rb
# loads it. Copy what you need into content/<your pack>/pack.rb.
#
# The guide: docs/LOGIC.md. Everything there is to choose from:
# docs/reference/LOGIC_REFERENCE.md. A playable example: content/logic_demo.
#
# The rooms and things named here belong to an area "harbor" of your own.

# ------------------------------------------------------------------- rules
# A condition with a name. Usable wherever the engine takes a condition.
rule :harbor_friend, name: "A friend of the harbor", why: "standing with the harbor guild, or a harbor pass",
                     when: { any: [{ faction: "harbor_guild", min: 100 }, { has: "harbor:pass" }] }

rule :night_shift, when: { any: [{ compare: ["time.hour", ">=", 20] }, { compare: ["time.hour", "<", 6] }] }

# ---------------------------------------------------------------- triggers
# Before: may refuse. The engine has been asked already.
trigger :customs, on: :before_move, attach: "exit:harbor:quay/north",
                  when: { all: [{ rule: "harbor_friend" }, { not: { has: "harbor:contraband" } }] },
                  refuse: true, failure: "The customs officer shakes her head. \"Not with that, and not without a pass.\"",
                  failure_others: "%{actor} is turned away at the gate."

# After: acts. All of it happens, or none of it.
trigger :ferryman, on: :say, attach: "npc:harbor:ferryman", when: { event: { text: "across" } }, cooldown: 10,
                   do: [{ money: { crowns: -3 } }, { move: "harbor:island", who: "actor" }, { tell: "The ferryman rows you across.", kind: "movement" }],
                   failure: "The ferryman holds out his hand. \"Three crowns.\""

# For everybody, once each; branches, chance and values of their own.
trigger :first_visit, on: :enter, attach: "area:harbor", once: true,
                      do: [{ set: { harbor_visits: 1 } }, { give: "harbor:leaflet" },
                           { if: { skill: "navigation", min: 100 }, then: [{ tell: "You know these waters from your charts." }], else: [{ tell: "Gulls cry. You have never been here." }] },
                           { choose: [[{ echo: "A bell rings." }], [{ echo: "Somebody whistles." }]], when: { rule: "night_shift" } }]

# At a thing of any kind, through its property: triggers: ["rusty"]
trigger :rusty, on: :operate, do: [{ echo: "%{item} creaks.", kind: "environment" }], chance: 50

# A block is trusted code of the pack. It runs in the same unit as the actions.
trigger :harbor_counter, on: :enter, attach: "room:harbor:office" do |run, api|
  api.tell(run.actor, "You are in the office for the #{run.data['trigger_count']}. time.")
end

# An action of the pack's own, which builders may then use by its name:
#   {"fireworks": "red"}
trigger_action :fireworks, doc: "lights fireworks of a color", args: :text do |run, color, api|
  api.broadcast(run.room, "A rocket bursts into #{color} stars.", kind: :environment)
end

# ----------------------------------------------------------------- scripts
action_script :raise_drawbridge, name: "Raise the drawbridge",
                                 when: { exit: "harbor:quay/east", state: "open" },
                                 do: [{ door: "harbor:quay/east", do: "close" }, { echo: "The drawbridge goes up.", room: "harbor:quay" },
                                      { timer: "drawbridge_down", do: "restart" }]

# ------------------------------------------------------------------ timers
# Kept across restarts. downtime: what happens with the time the server was down.
timer :drawbridge_down, after: "5m", times: 1, start: :manual, do: [{ door: "harbor:quay/east", do: "open" }, { echo: "The drawbridge comes down.", room: "harbor:quay" }]
timer :tide, name: "High tide", every: "6h", downtime: :skip, do: [{ condition: "high_tide", scope: "area:harbor", value: 50, seconds: 3600 }, { script: "raise_drawbridge" }]
timer :still, name: "The still", every: "10m", times: 6, owner: :entity, start: :manual, downtime: :catch_up, catch_up: 6,
              do: [{ spawn: "harbor:bottle", into: "here", limit: 12 }]

# ------------------------------------------------------- from any other hook
on :quest_completed do |event|
  api.start_timer(:tide, seconds: 60) if event[:quest] == "harbor:flood"
  api.act([{ "fireworks" => "green" }], actor: event[:actor]) if api.rule?("harbor_friend", event[:actor])
end

# ------------------------------------------------------- kinds of messages
message_category :harbor_news, name: "Harbor news", doc: "what the harbor office calls out", priority: "low"

every 1800, name: "harbor news" do |api|
  api.broadcast(api.room("harbor:quay"), "The harbor office calls out the next departures.", kind: :harbor_news)
end
