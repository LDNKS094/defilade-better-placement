# Better Placement

**English** · [简体中文](README.zh-CN.md)

Rotate buildings, see a translucent model before committing, and check the ground around your cursor in **Defilade Demo**. Requires **DefiladeSE**. The community mod pack is optional.

## Installation

1. Install DefiladeSE and close the game.
2. Copy the entire `better_placement` folder into `%APPDATA%\Godot\app_userdata\Defilade\mods\`.
3. Start the game and select **Better Placement** in the SE mod menu. Check that the mod is enabled.

The resulting path must end in `mods\better_placement\mod.json`. If you used the development version called Build Facing, remove its old `build_facing` folder before installing. The new ID has its own settings.

## Controls

- Click to use the default orientation. Hold the left mouse button and drag to choose a direction, then release to place.
- With **Free rotation** enabled, hold **Ctrl** while dragging for any angle. Release Ctrl to snap back to four directions.
- Use **Esc** or right-click to cancel a drag. Placement also works during tactical pause.

In single-player, rotation covers ordinary facilities, open-ground FOBs, forts, watchtowers, tank pits and the initial radar truck deployment. Outposts keep their native free rotation. Conversions inside existing buildings, docks and structures attached to trenches or tunnels follow their original placement rules.

## Settings

Open **Better Placement** in the mod configuration menu (MCM). **Changes take effect in the next match.** Direction arrows are included automatically.

| Setting | Default | Effect |
| --- | --- | --- |
| Free rotation | Off | Enables Ctrl-drag in single-player. |
| Model previews | On | Shows translucent models in placement colors. Turn off for footprint blocks and native grid and line previews. |
| Placement range | On | Shows buildable ground within 40 m of the cursor for additional tools. Existing facility and FOB zones remain available. |

Grid and line previews follow the cursor. Building previews keep their range centered on the placement point while you turn. The green area updates in batches. Use the current placement indicator for the final check, especially near trenches, along overlapping paths or when supplies are low.

With the Simplified Chinese patch enabled, the settings and camouflage net hints appear in Chinese.

## Multiplayer preview (experimental)

Hosts and clients automatically use the game's placement and synchronization rules. Better Placement adds local previews. The single-player free rotation setting has no effect in multiplayer.

- With DefiladeSE alone, buildings rotate only where the game already supports it.
- With the 2.98 community pack, previews follow its four-way controls. On a regular FOB the arrow indicates the preferred entrance. The perimeter stays fixed.

Live testing on two computers is still pending. Follow the multiplayer mod's version requirements.

## Compatibility

Buildings added through the standard facility tools and creation flow can inherit rotation. Custom build menus and other mods that replace placement logic may conflict. At oblique angles, road and visibility checks approximate the footprint with narrow strips, so very tight clearances can differ from the visible outline.

## License

Better Placement is licensed under the [MIT License](LICENSE). Game assets, DefiladeSE and third-party mods remain subject to their own terms.
