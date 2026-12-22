# Changelog

## Unreleased

Changes since v0.2.0.

### Saved matches

- Saved matches keep their rotation mode. New matches and saves without a recorded mode use the current **Free rotation** setting. Loading a save leaves your MCM preferences unchanged.
- Model previews and placement range use your current settings each time you start or load a match.
- Loading a match restores rotated buildings, FOB walls, bunkers, tank pit openings and vehicles already leaving factories. Unfinished tank pits can resume construction at their saved angle.
- Keep Better Placement enabled when loading a modded save. Without it, buildings can retain their orientation while vehicle exits shift and pathfinding obstacles disappear.

### Placement previews

- Factory sites now show how many sampled directions are available. Brighter green means more directions work. The building preview shows whether the exact angle you choose is valid.
- The range overlay hides while you drag to rotate a building. It stays visible while you draw lines or place grid items.
- Placement previews now reuse nearby samples, prepare expensive ranges during idle time and refresh affected areas when facilities change. Cursor-based highlights follow the current area without leaving a trail.

### Fixes

- Factory clearance checks follow the rotated exit lane, including after loading a save. The old exit no longer reserves space.
- Outpost trenches can connect to rotated FOBs and bunkers. Link markers and spacing guides follow the base orientation.
- Fixed missing range previews when opening a build tool while paused and stale highlights after switching tools or removing obstacles.

### Installation

- Better Placement now includes a native script patcher. Fully restart the game after enabling or disabling the mod. Changing MCM settings does not require a restart.
