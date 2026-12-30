# Changelog

## Unreleased

- Reduced frame stalls when previewing concrete bunkers near cliffs.
- Improved how tank trench placement ranges follow the cursor during fast camera movement.

- Fixed stuttering when previewing tank trenches in SoloSplit on maps with many buildings.

- Fixed valid supply route edits being rejected when the game omitted a short final stretch of road.
- Dragging a private branch onto its shared road now moves the junction without doubling back through the old one.

- Enforced campaign defense lines in placement previews and angled tank pit orders.
- Aligned mine and concrete wall models with the game's placement checks.
- Added recovery for a rejected SoloSplit supply route update when the battle route is still unchanged. The next edit refreshes the route and must be checked again.
- Preserved ambiguous crossing planks for a later road sync instead of removing a potentially unrelated plank.
- Reduced placement preview spikes after construction.
- Sped up Outpost previews near trenches, buildings, supply roads and high ground.
- Fixed false positives near buildings in Outpost range previews.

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
