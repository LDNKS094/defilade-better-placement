# Better Placement

**English** · [简体中文](README.zh-CN.md) · [Changelog](CHANGELOG.md)

Adds building rotation, translucent model previews and a placement range indicator around the cursor to **Defilade**. Requires **DefiladeSE**.

## Features

- Draw trenches across roads. Crews lay planks as they dig.
- Reroute supply lorries, share roads between FOBs, and preview delivery estimates before committing.
- Drag to rotate buildings and point factory exits in the direction you want.
- See the building model before you place it, instead of just a colored footprint.
- Green highlights show where you can build nearby, taking the guesswork out of placement.
- Reuses and optimizes the game's placement logic to keep overhead low.


[![](screenshots/placement-preview.png)](screenshots/placement-preview.png)

| Tank pits at different angles | Buildings arranged around trenches |
| :---: | :---: |
| [![Tank pits at different angles](screenshots/tank-pit-rotation.png)](screenshots/tank-pit-rotation.png) | [![Buildings arranged around trenches](screenshots/base-layout.png)](screenshots/base-layout.png) |

## Installation

1. Install DefiladeSE and leave the process setting on **Auto**. Better Placement supports single-process play and SoloSplit in single-player games.
2. Extract the ZIP into the game folder containing `Defilade.exe`, usually `SteamLibrary\steamapps\common\Defilade\`.

## Controls

- Hold the left mouse button and drag to choose a direction. Release to place the building.
- With **Free rotation** enabled, hold **Ctrl** while dragging to rotate freely.

### Supply routes

Select a completed friendly FOB to highlight its supply route.

- Drag the route to add a waypoint, or drag a waypoint to move it. Release to confirm. Right-click while dragging to cancel.
- Right-click a waypoint to remove it.
- Drag onto another supply route to join it. Both FOBs can edit the shared blue section. Removing the junction separates the routes.
- To join sooner, drag one branch onto the other before they meet. The old junction becomes a waypoint unless another route still joins there.
- Choose **Reselect Supply Base**, then click a friendly base or the supply entrance at the map edge.

## Settings

Open **Better Placement** in the mod configuration menu (MCM).

| Setting | Default | Effect |
| --- | --- | --- |
| Free rotation | Off | Hold Ctrl while dragging to rotate freely in single-player. |
| Model previews | On | Shows a translucent model during placement. |
| Placement range | On | Shows buildable ground around the cursor for additional tools. |
| Fade range edges | On | Softens the outer edge of the cursor range. Turn off to use the original game shader and outline. |
| Performance diagnostics | Off | Shows frame times and logs slow frames to `user://better_placement_perf.jsonl`. Takes effect immediately. |

## Compatibility

Modded buildings that use the game's standard facility tools and construction process can gain rotation support automatically. Custom build menus and mods that replace placement logic may conflict.

## License

Better Placement is licensed under the [MIT License](LICENSE). Game assets, DefiladeSE and third-party mods remain subject to their own terms.
