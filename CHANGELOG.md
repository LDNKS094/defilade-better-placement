# Changelog

## Unreleased

Changes since v0.2.0.

### Saved matches

- Better Placement now supports saving and loading matches.
- New matches and vanilla saves use your current rotation setting. Matches saved with Better Placement keep their original rotation mode.
- After removing Better Placement, start a new match to avoid unexpected issues with existing saves.

### Placement previews

- Factory previews highlight locations where at least one sampled orientation fits.
- Placement highlights follow the cursor. Turn off edge fading to keep the original shader and outline.

### Performance

- Placement previews now appear and update faster, including some base-game previews.
- Free-placement FOB and tank pit previews now warm up faster across the map in the background.
- Background FOB previews spread house conversion checks across frames.

### Fixes

- Reduced gaps when opening a placement preview or moving quickly across the map.
- Tank pit previews update when construction starts or is cancelled.
- Factory exit clearance follows the actual exit.
- Outposts can now connect to rotated FOBs.