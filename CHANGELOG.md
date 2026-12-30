# Changelog

## Unreleased

- Added support for SoloSplit in single-player games. Building rotation, supply route edits and trench crossings now work in both process modes.
- Reduced stuttering when previewing tank pits on built-up maps and concrete forts near cliffs.
- Improved how quickly tank pit ranges follow the cursor and refresh after construction or demolition.
- Sped up Outpost previews near trenches, buildings, supply roads and high ground. Fixed incorrect green areas near buildings.
- Updated placement checks near rocky terrain and shorelines for Defilade EA 0.1.283.
- Applied campaign defense lines to placement previews and angled tank pit orders.
- Aligned mine and concrete wall previews with the game's placement checks.
- Dragging a branch onto its shared supply road now moves the junction without doubling back through the old one.
- Fixed valid supply route edits being rejected when the game omitted a short final stretch of road.
- If SoloSplit fails to apply a route update, the next edit can restore the unchanged battle route. Check the route before retrying the edit.
- When several crossing planks overlap, road updates now retry removal once the correct plank can be identified.

## v0.4.0

- Faster Outpost range previews and quicker updates after construction.
- Updated facility placement for Defilade EA 0.1.277.
- Fixed a shutdown issue with DefiladeSE 1.3.0.
- Join supply routes and edit shared sections and junctions from either FOB.
- Choose an upstream FOB or connect directly to the supply entrance.
- Drag a completed FOB’s supply route to add or move waypoints. Preview delivery estimates while dragging. Right-click a waypoint to remove it.
- Player-drawn trenches can now cross roads. Planks follow road changes on both player-dug and Outpost trenches.

## v0.3.2

- Added placement ranges and matching preview outlines for HESCO barriers.
- Improved range preview performance near cliffs and on maps with many planned trenches.
- Trench and line previews now follow cursor movement more smoothly.
- Smoothed placement range edges when edge fading is enabled.
- Fixed placement range gaps on ramps when edge fading is enabled.
- Fixed stale placement ranges after construction and demolition.

## v0.3.1

- Added an experimental placement range display with optional edge fading.
- Significantly improved placement range performance and reduced stuttering.

### Fixes

- Reduced gaps in placement previews when opening a tool or moving the cursor quickly.
- Fixed stale placement ranges after starting or cancelling tank pit construction.

## v0.3.0

- Added support for saving and loading matches. Saved matches keep their rotation mode.
- Made placement previews appear and update faster, including some base-game previews.

### Fixes

- Fixed factory exit clearance checks for rotated factories.
- Fixed Outpost connections and range indicators around rotated FOBs.

## v0.2.0

- Added support for Defilade Early Access.
