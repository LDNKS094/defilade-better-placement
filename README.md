# Better Placement

**English** · [简体中文](README.zh-CN.md)

Adds building rotation, translucent model previews and a placement range indicator around the cursor to **Defilade**. Requires **DefiladeSE**.

## Features

- Drag to rotate buildings and point factory exits in the direction you want.
- See the building model before you place it, instead of just a colored footprint.
- Green highlights show where you can build nearby, taking the guesswork out of placement.
- Reuses the game's existing logic where possible to keep performance overhead low.


[![](screenshots/placement-preview.png)](screenshots/placement-preview.png)

| Tank pits at different angles | Buildings arranged around trenches |
| :---: | :---: |
| [![Tank pits at different angles](screenshots/tank-pit-rotation.png)](screenshots/tank-pit-rotation.png) | [![Buildings arranged around trenches](screenshots/base-layout.png)](screenshots/base-layout.png) |

## Limitations

- After you rotate a factory, the game still checks the exit lane in its original direction. It may block construction near the old exit and allow buildings to obstruct the actual exit. This limitation remains for now because fixing it would require extensive changes to the game's placement rules.

## Installation

1. Install DefiladeSE.
2. Extract the ZIP into the game folder containing `Defilade.exe`, usually `SteamLibrary\steamapps\common\Defilade\`.

## Controls

- Hold the left mouse button and drag to choose a direction. Release to place the building.
- With **Free rotation** enabled, hold **Ctrl** while dragging to rotate freely.

## Settings

Open **Better Placement** in the mod configuration menu (MCM).

- New matches use your current rotation setting. Saved matches keep their rotation mode. Saves without a recorded mode use your current setting.
- Model previews and placement range use your current settings when starting or loading a match. Changing these settings requires no game restart.
- Keep the mod enabled when loading a saved match. Removing it can leave buildings facing the right way while vehicle exits and pathfinding obstacles no longer line up.

| Setting | Default | Effect |
| --- | --- | --- |
| Free rotation | Off | Hold Ctrl while dragging to rotate freely in single-player. |
| Model previews | On | Shows a translucent model during placement. |
| Placement range | On | Shows buildable ground within 40 m of the cursor for additional tools. |

## Compatibility

Modded buildings that use the game's standard facility tools and construction process can gain rotation support automatically. Custom build menus and mods that replace placement logic may conflict.

## License

Better Placement is licensed under the [MIT License](LICENSE). Game assets, DefiladeSE and third-party mods remain subject to their own terms.
