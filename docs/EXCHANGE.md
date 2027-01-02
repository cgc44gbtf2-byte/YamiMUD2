# World content as files

*(1.1.9)* Areas, zones, rooms, prototypes and every kind of record as one JSON or YAML file: to keep, to show to somebody, or to take into another game. Related: [World Building](WORLD_BUILDING.md), [Studio](STUDIO.md), [Triggers and rules](LOGIC.md).

- [Taking something out](#taking-something-out)
- [Taking something in](#taking-something-in)
- [Names that exist already](#names-that-exist-already)
- [Taking it back](#taking-it-back)
- [What is in a file](#what-is-in-a-file)
- [What is never in a file](#what-is-never-in-a-file)
- [Writing a file by hand](#writing-a-file-by-hand)
- [Limits](#limits)

## Taking something out

```
content export area:mill as mill
content export zone:north+areas and quest:old_well as north yaml
```

| What | |
|---|---|
| `area:mill` | an area with its rooms, ways, prototypes, resets and records |
| `room:mill:yard`, `npc:mill:miller`, `item:mill:sack`, `vehicle:mill:cart` | one room with its ways, or one prototype |
| `zone:north`, `zone:north+areas` | a zone and the zones in it, without or with their areas |
| `quest:old_well`, `quest:mill:old_well`, `trigger:mill:bell` | one record: a global one, or an area's |
| `records:quest` | every record of a kind |
| `pack:combat` | the areas of a content pack, and those of its definitions that are data |
| `world` | everything the builders made |

Several at once are joined with `and`. The file is written to `exchange/` in the data directory; `content files` lists them. The Studio's page **Content Exchange** does the same and gives the file to the browser. Builders may take out the areas they build, and what is in them; the rest takes an administrator.

What is taken out is what is live, not a draft. A definition of a content pack that has a block of Ruby cannot be data: it is not in the file, and the file says so (`left_out`).

## Taking something in

Only administrators import, in two steps.

```
content preview mill
content import 4
```

`preview` reads the file (put it into `exchange/` in the data directory, or give it to the Studio's page) and changes nothing. It says what is new, what is the same as here and what is here already and different, and it checks everything together as if it were there: ways that lead nowhere, prototypes, quests, triggers and rules, statistics, resources and packs that are missing. Errors stop an import. Warnings do not, but read them: content that names what is not here will not work.

`import` takes the number that `preview` gave. Areas and records are put into force in one step, between two moments of the game. Either all of it is there afterwards, or nothing has changed. Players who are in an area that is replaced stay in it. If somebody has changed one of the areas since the preview, it says so and does nothing; look again.

An area under somebody's draft can be imported; publishing the draft afterwards is then refused until the draft is brought up to date, as with any other change of the live area.

## Names that exist already

Nothing is overwritten unless you say so. If something is here already and different, the import stops and lists it. Then:

| | |
|---|---|
| `content preview mill mill=old_mill` | takes the area in under another name; everything in the file that names it is changed with it |
| `content preview mill skip` | leaves what is here as it is, and takes in the rest |
| `content preview mill replace` | overwrites it |

Import the same file twice and nothing happens: everything is the same.

## Taking it back

`content imports` lists the last 50, and `content undo 7` takes one back: areas that were new are removed, areas that were there are as they were before, and so are zones and global records. Players in an area that goes away are brought to the start room. If a later import has changed the same areas, take that back first. What players did in the meantime with things from the import stays theirs.

## What is in a file

```json
{
  "format": "yamimud-content", "schema": 1, "name": "mill", "engine": "1.1.9",
  "requires": {"engine": ">= 1.1.9", "packs": ["rpg", "equipment"], "refs": ["town:square"]},
  "content": {
    "zones": [], "terrains": {}, "records": {"faction": {"millers": {"name": "The Millers"}}},
    "areas": [{"key": "mill", "name": "The Mill", "rooms": [], "prototypes": [], "resets": [], "records": {}}],
    "parts": []
  },
  "checksum": "..."
}
```

- `requires` names the packs whose definitions it uses, and rooms and prototypes outside it that it leads to.
- `content.areas` are whole areas, in the form they have under `world/` of a pack. `content.parts` are single rooms, prototypes or records of an area; they go into the area of that name, which has to be there.
- `checksum` is of the content. If it does not match, the file is damaged and is refused.
- `schema` is the version of this form. An engine reads files up to its own schema and says so when a file is newer.

## What is never in a file

No passwords, accounts, characters, possessions, mail, notes, logs, addresses or session tokens, and no Ruby. The names of an area's builders and a zone's owners are left out too. What a room holds at the moment (dropped things, players, corpses) is not content.

## Writing a file by hand

A file is plain data, so it can be written or changed with an editor or a script; remove `checksum` then. This one adds a trigger and a rule to an area that is there:

```yaml
format: yamimud-content
schema: 1
name: mill bell
content:
  parts:
    - area: mill
      records:
        rule:
          miller: {when: {faction: millers, min: 100}, why: standing with the millers}
        trigger:
          bell:
            "on": enter
            attach: ["room:mill:yard"]
            when: {rule: miller}
            do: [{echo: "The bell of the mill rings."}]
```

(In YAML `on` has to be quoted, or it means *true*.)

Everything is checked as if it had been typed in the Studio. YAML is read as plain data: no tags that make objects, and no references.

## Limits

A file has at most 64 MB and may be nested 64 deep. Large files are read and checked in slices beside the game; putting them in force is one pause, about a tenth of a second for an area of 1,000 rooms. An export from a newer engine may use fields that an older one does not know; they are errors there, never ignored in silence.
