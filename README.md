# AutoDeclineInvite (Ball Gate Addon)

An all-in-one quality-of-life addon for the `_forever_` private server, written as a single Lua file.

- Addon name: `AutoDeclineInvite`
- Version: see `AutoDeclineInvite.toc`
- Client: Interface `16001` (WoW Forever)
- Author: eddy

## Features

### Grouping & invites
- Automatically declines party invites (can auto-accept Battle.net friends / guild members)
- Logs every invite (who, class, zone) with a browsable history
- Whisper-keyword auto invite (default `123`)

### Announcements
- Level-up announcement: time for the level, kill count, gold earned
- Dungeon rare-loot announcement: `【球门通报】<instance> 掉落<item>`
- Loot history and item value estimation

### Class helpers
- Hunter:
  - Trueshot Aura missing reminder
  - Missing pet reminder
  - Aspect reminder (Beast / Hawk / Cheetah, picked from your talents)
  - Tracking suggestion based on the target's creature type
  - Raptor-dance monitor: 0–10 yard range bar (yellow = melee / red = 5–8 yd dead zone / blue = ranged), melee swing bar, and a "back off" hint after each swing
- Priest: Inner Fire / Power Word: Fortitude / Divine Spirit missing reminders
- Alert icons: shown only when needed, hidden when the buff is present, fixed positions, Alt+right-click to drag

### Misc
- Reputation / XP bar
- Auto restock ammo, mage reagents and paladin symbols
- Gathering node alerts (herbs, ore, fishing pools)
- Minimap button (left click = toggle, right click = settings)

## Installation

1. Copy the whole `AutoDeclineInvite` folder into:
   `World of Warcraft\_forever_\Interface\AddOns\AutoDeclineInvite\`
2. Restart the game or `/reload`
3. Right-click the minimap icon to open settings


## Ready-to-install build

Every release is committed with a packaged zip:

- `dist/AutoDeclineInvite.zip` — extract it into `Interface/AddOns/` and you are done.
## Files

| File | Description |
|---|---|
| `AutoDeclineInvite.lua` | Main addon file (all features) |
| `AutoDeclineInvite.toc` | Addon manifest |
| `GatherNodes.lua` | Gathering node data |
| `Media/icon.tga` | Minimap icon |
| `默认值说明.md` | Default values for every setting (Chinese) |

## Slash commands

| Command | Description |
|---|---|
| `/adi` | Toggle the addon |
| `/adi bufs` | Show current buff detection state |
| `/adi alertstate` | Show alert state |
| `/adi loothist` | Show loot history |
| `/adi why` | Explain tracking / alert decisions |
| `/adi kills` | Show kill statistics |

## Development notes (important)

This addon is a **single Lua file**, and the main chunk is limited to **200 top-level locals**. Exceeding it makes the whole file fail to compile:

```
AutoDeclineInvite.lua:XXXX: main function has more than 200 local variables
```

When that happens the addon **completely disappears in game** (no minimap icon, no settings, no features), and a plain syntax check will not catch it.

Always run the checks after any change:

```bash
npm install           # first time: installs luaparse + fengari
node tools/check.mjs  # syntax + top-level local count + real Lua compile
node tools/deploy.mjs # if the check passes: copy to the game folder and build the zip
```

A `pre-commit` hook runs `tools/check.mjs` and rejects commits that exceed the limit.

When adding features, attach state to existing tables (`Tracking.*`, `AlertDiag.*`, `RaptorDance.*`, …) instead of declaring new top-level `local`s.

## Credits

The range-bar measurement and estimation logic (`C_Item.IsItemInRange` / `C_Spell.IsSpellInRange` / `CheckInteractDistance` + position fitting + pixel easing) is ported from **CyberMW** by its author.

