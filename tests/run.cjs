'use strict';
const fs = require('fs'), path = require('path'), cp = require('child_process');
const read = file => fs.readFileSync(file, 'utf8');
const write = fs.writeFileSync;
let work;

const probes = new Map([
  ['--save', 'save.gd'],
  ['--save-factory', 'save.gd'],
  ['--save-four-way', 'save.gd'],
  ['--save-routes', 'save_routes.gd'],
  ['--split-save-routes', 'split_save_routes.gd'],
  ['--split-save-routes-reverse', 'split_save_routes.gd'],
  ['--angles', 'angles.gd'],
  ['--native-edge', 'native_edge.gd'],
  ['--background', 'background.gd'],
  ['--range-jobs', 'range_jobs.gd'],
  ['--range-performance', 'range_performance.gd'],
  ['--range-obstacles', 'range_obstacles.gd'],
  ['--range-defend', 'range_defend.gd'],
  ['--range-water-tools', 'range_water_tools.gd'],
  ['--range-pit-clip', 'range_water_tools.gd'],
  ['--split', 'split.gd'],
  ['--split-pit', 'split_pit.gd'],
  ['--pit-preview', 'pit_preview.gd'],
  ['--split-tower', 'split_tower.gd'],
  ['--split-fob', 'split_fob.gd'],
  ['--split-routes', 'split_routes.gd'],
  ['--split-dynamics', 'split_dynamics.gd'],
  ['--split-crossings', 'split_crossings.gd'],
  ['--split-inflight', 'split_inflight.gd'],
  ['--split-factory', 'split_factory.gd'],
  ['--split-factory-save', 'split_factory.gd'],
  ['--split-factory-natural', 'split_factory.gd'],
  ['--split-facilities', 'split_factory.gd'],
  ['--outpost', 'outpost.gd'],
  ['--outpost-rocks', 'outpost.gd'],
  ['--road-planks', 'road_planks.gd'],
  ['--crossings', 'crossings.gd'],
  ['--inflight', 'inflight.gd'],
  ['--bridges', 'bridges.gd'],
  ['--join', 'join.gd'],
  ['--upstream', 'upstream.gd'],
  ['--routes', 'routes.gd'],
  ['--route-endpoints', 'route_endpoints.gd'],
  ['--merge', 'merge.gd'],
  ['--follow', 'follow.gd'],
  ['--diagnostics', 'diagnostics.gd'],
  ['--slopes', 'slopes.gd'],
  ['--rocks', 'rocks.gd'],
  ['--workers', 'workers.gd'],
  ['--nest', 'nest.gd'],
  ['--houses', 'houses.gd'],
]);
const modifiers = new Map([
  ['--static', null],
  ['--one', null],
  ['--range-performance-loading', '--range-performance'],
  ['--range-performance-profile', '--range-performance'],
  ['--pit-preview-four-way', '--pit-preview'],
  ['--facility-slices', '--range-jobs'],
  ['--facility-switch', '--range-jobs'],
  ['--facility-sites', '--range-jobs'],
  ['--facility-river', '--range-jobs'],
  ['--keep', null],
  ['--no-fade', null],
  ['--factory-four-way', '--split-factory'],
  ['--fob-four-way', '--split-fob'],
  ['--tower-four-way', '--split-tower'],
  ['--no-previews', '--split-factory'],
  ['--edits', '--follow'],
  ['--vanilla', '--bridges'],
]);

function checkFiles(game) {
  require('./range_coverage.cjs')();
  const mod = path.resolve(__dirname, '../better_placement');
  const manifest = JSON.parse(read(path.join(mod, 'mod.json')));
  const api = read(path.join(game, 'mods/DefiladeSE/core/DefiladeAPI.gd'));
  const methods = new Set(Array.from(api.matchAll(/^func (\w+)\(/gm), m => m[1]));
  const files = fs.readdirSync(mod, {recursive:true}).filter(n => n.endsWith('.gd'));
  const missing = new Set();
  const check = name => {
    if (!fs.existsSync(path.join(mod, name))) missing.add(name);
  };
  check(manifest.entry);
  check('native/defilade_patch.dll');
  const rules = {
    crossings: 'trench_kind blast_crossings_without_outpost',
    facility: 'near_body near_exit pad_building pad_fob pad_trench pad_water pad_rock pad_door pad_delivery pad_lane',
    factory: 'existing corner0 corner1 facility base building river',
    fob: 'outpost_heads base_spacing post_spacing outpost_range_ring house_range',
    nest: 'nest_geometry',
    pit: 'near_pit',
    split_facility: 'send_facility_yaw receive_facility_yaw',
    split_fob: 'send_fob_yaw receive_fob_yaw',
    split_pit: 'receive_pit_geometry',
    split_routes: 'receive_route_points',
    split_tower: 'receive_tower_yaw',
    supply_line: 'route_editor_supply_line',
  };
  for (const [name, expected] of Object.entries(rules)) {
    const file = 'patches/' + name + '.patch';
    check(file);
    if (missing.has(file)) continue;
    const ids = Array.from(read(path.join(mod, file)).matchAll(/^@id\s+(\S+)/gm), m => m[1]);
    if (ids.sort().join(' ') !== expected.split(' ').sort().join(' '))
      throw Error('Unexpected patch IDs in ' + file + ': ' + ids.join(' '));
  }
  for (const file of files) {
    const source = read(path.join(mod,file));
    for (const [, name] of source.matchAll(/"([\w/]+\.gd)"/g)) check(name);
    for (const [, name] of source.matchAll(/\b_?api\.(\w+)\(/g))
      if (!methods.has(name)) missing.add('SE.' + name);
  }
  if (missing.size) throw Error('Missing dependencies: ' + [...missing].join(', '));
  console.log('Static checks passed: ' + manifest.id + ' ' + manifest.version + ', scripts=' + files.length);
}

function main(args) {
  const flags = new Set(args);
  const selected = [...flags].filter(flag => probes.has(flag));
  for (const flag of flags) {
    if (!probes.has(flag) && !modifiers.has(flag)) throw Error('Unknown option: ' + flag);
  }
  if (selected.length > 1) throw Error('Choose one probe: ' + selected.join(', '));
  const [selection] = selected;
  for (const [flag, requiredProbe] of modifiers) {
    if (requiredProbe && flags.has(flag) && selection !== requiredProbe)
      throw Error(flag + ' requires the ' + requiredProbe + ' probe');
  }
  const game = path.resolve(__dirname, '../../../..');
  checkFiles(game);
  if (flags.has('--static')) return;
  if (flags.has('--one') && !['--range-jobs','--range-defend','--range-water-tools','--range-pit-clip','--pit-preview','--range-performance'].includes(selection)) throw new Error('--one requires a range probe or --pit-preview');
  if (flags.has('--no-fade') && !['--follow','--range-pit-clip'].includes(selection)) throw new Error('--no-fade requires --follow or --range-pit-clip');
  const pitClip = selection === '--range-pit-clip';
  const keep = flags.has('--keep');
  const factoryOnly = selection === '--save-factory';
  const fourWay = selection === '--save-four-way';
  const probe = probes.get(selection) ?? 'placement.gd';
  const splitRouteSave = probe === 'split_save_routes.gd';
  const reverseRouteSave = selection === '--split-save-routes-reverse';
  const routeSave = selection === '--save-routes' || splitRouteSave;
  const save = routeSave || probe === 'save.gd';
  const bridges = probe === 'bridges.gd';
  const inflight = probe === 'inflight.gd';
  const routeEndpoints = probe === 'route_endpoints.gd';
  const rangeJobs = ['range_jobs.gd', 'range_defend.gd', 'range_obstacles.gd', 'range_water_tools.gd', 'range_performance.gd'].includes(probe);
  const rangePerformance = probe === 'range_performance.gd';
  const edits = flags.has('--edits');
  const vanilla = flags.has('--vanilla');
  const outpostRocks = selection === '--outpost-rocks';
  const splitFactory = probe === 'split_factory.gd';
  const splitTower = probe === 'split_tower.gd';
  const towerFourWay = flags.has('--tower-four-way');
  const splitDynamics = probe === 'split_dynamics.gd';
  const splitInflight = probe === 'split_inflight.gd';
  const pitPreview = probe === 'pit_preview.gd';
  const splitFob = probe === 'split_fob.gd';
  const fobFourWay = flags.has('--fob-four-way');
  const factoryFree = !flags.has('--factory-four-way');
  const previews = !flags.has('--no-previews');
  const body = (rangeJobs ? read(path.join(__dirname, 'range_upload.gd')) + '\n' : '') + read(path.join(__dirname, probe))
    .replace('# Include range_performance_facility', () => read(path.join(__dirname, 'range_facilities.gd')).split('func _facility_river(')[0].replace('range_api.get_game()', 'perf_api.get_game()'))
    .replace('const RANGE_PERFORMANCE_LOADING := false', () => 'const RANGE_PERFORMANCE_LOADING := ' + flags.has('--range-performance-loading'))
    .replace('const RANGE_PERFORMANCE_ONE := false', () => 'const RANGE_PERFORMANCE_ONE := ' + flags.has('--one'))
    .replace('const PIT_PREVIEW_ONE := false', () => 'const PIT_PREVIEW_ONE := ' + flags.has('--one'))
    .replace('const PIT_PREVIEW_FOUR_WAY := false', () => 'const PIT_PREVIEW_FOUR_WAY := ' + flags.has('--pit-preview-four-way'))
    .replace('const PIT_CLIP := false', () => 'const PIT_CLIP := ' + pitClip)
    .replace('# Include split_factory_save.gd', () => read(path.join(__dirname, 'split_factory_save.gd')))
    .replace('const FACTORY_SAVE := false', () => 'const FACTORY_SAVE := ' + (selection === '--split-factory-save'))
    .replace('# Include split_facilities.gd', () => read(path.join(__dirname, 'split_facilities.gd')))
    .replace('const CHECK_ORDINARY := false', () => 'const CHECK_ORDINARY := ' + (selection === '--split-facilities'))
    .replace('const TOWER_FOUR_WAY := false', () => 'const TOWER_FOUR_WAY := ' + towerFourWay)
    .replace('const FOUR_WAY_FOB := false', () => 'const FOUR_WAY_FOB := ' + fobFourWay)
    .replace('const FACTORY_NATURAL := false', () => 'const FACTORY_NATURAL := ' + (selection === '--split-factory-natural'))
    .replace('const FACTORY_FREE := true', () => 'const FACTORY_FREE := ' + factoryFree)
    .replace('const FACTORY_PREVIEWS := true', () => 'const FACTORY_PREVIEWS := ' + previews)
    .replace('const OUTPOST_ROCKS := false', () => 'const OUTPOST_ROCKS := ' + outpostRocks)
    .replace('# Include range_sites.gd', () => read(path.join(__dirname, 'range_sites.gd')))
    .replace('const FACILITY_RIVER := false', () => 'const FACILITY_RIVER := ' + flags.has('--facility-river'))
    .replace('const FACILITY_SITES := false', () => 'const FACILITY_SITES := ' + flags.has('--facility-sites'))
    .replace('# Include range_facilities.gd', () => read(path.join(__dirname, 'range_facilities.gd')))
    .replace('const FACILITY_SLICES := false', () => 'const FACILITY_SLICES := ' + (flags.has('--facility-slices') || flags.has('--facility-switch')))
    .replace('const FACILITY_SWITCH := false', () => 'const FACILITY_SWITCH := ' + flags.has('--facility-switch'))
    .replace('# Include ranges.gd', () => read(path.join(__dirname, 'ranges.gd')))
    .replace('# Include inflight helpers', () => {
      const source = read(path.join(__dirname, 'inflight.gd'));
      return source.split('func inflight_find_detour')[0] +
        'func inflight_distance' + source.split('func inflight_distance')[1].split('func probe')[0];
    })
    .replace('# Include split route save helpers', () => {
      const methods = file => read(path.join(__dirname, file));
      const slice = (source, from, to) => {
        const start = source.indexOf('func ' + from + '(');
        const end = source.indexOf('func ' + to + '(');
        if (start < 0 || end <= start) throw Error('Missing route-save helpers: ' + from + ', ' + to);
        return source.slice(start, end);
      };
      const routes = methods('split_routes.gd');
      return [
        "const CROSSING_KIND := FrontWorks.Kind.FIRE",
        slice(routes, '_route_fixture', '_route_drop'),
        slice(routes, '_wait_reply', '_candidate'),
        slice(routes, '_build_route_fob', '_upstream'),
        slice(methods('crossings.gd'), 'crossing_fit', 'crossing_spans'),
        methods('road_planks.gd').split('func road_plank_fob(')[0],
        slice(methods('road_planks.gd'), 'road_plank_fixture', 'road_plank_over'),
        slice(methods('split_crossings.gd'), '_publish_crossing', '_damage_crossing'),
        methods('save_routes.gd').split('func probe(')[0],
        'func pause_split_save(' + methods('split_factory_save.gd').split('func pause_split_save(')[1],
      ].join('\n');
    })
    .replace('# Include split crossing helpers', () => {
      const routes = read(path.join(__dirname, 'split_routes.gd'));
      const planks = read(path.join(__dirname, 'road_planks.gd'));
      const crossings = read(path.join(__dirname, 'crossings.gd'));
      return [
        routes.slice(routes.indexOf('func _route_fixture('), routes.indexOf('func _route_drop(')),
        routes.slice(routes.indexOf('func _wait_reply('), routes.indexOf('func _candidate(')),
        routes.slice(routes.indexOf('func _build_route_fob('), routes.indexOf('func _upstream(')),
        crossings.split('func probe(')[0],
        planks.split('func road_plank_fob(')[0],
        planks.slice(planks.indexOf('func road_plank_fixture('), planks.indexOf('func road_plank_battle_damage('))
      ].join('\n');
    })
    .replace('# Include native bridge fixture', () => read(path.join(__dirname, 'bridges.gd')).split('func bridges_live_over')[0])
    .replace('# Include split join helpers', () => {
      const source = read(path.join(__dirname, 'join.gd'));
      const names = ['join_preview_midway', 'join_waypoint_segment', 'join_tail_matches',
        'join_dependency_state', 'join_world', 'join_road_shape', 'join_snapshot'];
      const methods = source.split(/(?=^func )/m);
      const helpers = names.map(name => methods.find(method => method.startsWith('func ' + name + '(')));
      if (helpers.some(method => !method)) throw Error('Missing join regression helper');
      const rejoin = read(path.join(__dirname, 'join_rejoin.gd')).split('func join_rejoin_matrix')[0];
      return 'const JOIN_TEST_EPSILON := 0.05\n' + helpers.join('\n') + rejoin;
    })
    .replace('# Include join_rejoin.gd', () => read(path.join(__dirname, 'join_rejoin.gd')))
    .replace('const FOLLOW_EDITS := false', () => edits ? 'const FOLLOW_EDITS := true' : 'const FOLLOW_EDITS := false');
  const fixtureDir = path.join(game, 'dev/defilade-ea-test/scripts');
  const split = ((rangeJobs || pitPreview) && !flags.has('--one')) || splitRouteSave || probe === 'split_crossings.gd' || splitDynamics || splitInflight || probe === 'split_routes.gd' || probe === 'split.gd' || probe === 'split_pit.gd' || splitFactory || splitFob || splitTower;
  let fixture = read(path.join(fixtureDir,'fixture.gd')).replace('TPS_ENABLED','false')
    .replaceAll('SOVIET CITY', (bridges || splitDynamics || flags.has('--facility-river')) ? 'DESERT RIVER' : outpostRocks || splitInflight || pitPreview || rangeJobs || routeEndpoints || ['rocks.gd', 'slopes.gd', 'inflight.gd'].includes(probe) ? 'DESERT' : 'SOVIET CITY');
  if (cp.execFileSync('tasklist.exe',['/FI','IMAGENAME eq Defilade.exe'],{encoding:'utf8',windowsHide:true}).toLowerCase().includes('defilade.exe'))
    throw Error('Close Defilade before starting the isolated match');
  const dev = fs.realpathSync(path.join(game, 'dev'));
  const binaries = ['Defilade.exe', 'Defilade.pck', 'libgodotsteam.windows.template_release.x86_64.dll',
    'libsentry.windows.release.x86_64.dll', 'libsentry_orig.dll', 'steam_api64.dll', 'crashpad_wer.dll'];
  for (const file of binaries) fs.accessSync(path.join(game, file));
  work = fs.mkdtempSync(path.join(dev, '.ea-test-'));
  const local = file => path.join(work, file);
  // Shared files must never be opened for writing.
  for (const file of binaries) fs.linkSync(path.join(game, file), local(file));
  const copy = (from, to) => fs.cpSync(from, local(to), {
    recursive: true, dereference: true, filter: f => !f.endsWith('.log')
  });
  copy(path.join(game, 'mods/DefiladeSE'), 'mods/DefiladeSE');
  if (!vanilla) copy(path.join(__dirname,'../better_placement'), 'mods/better_placement');
  if (rangePerformance) require('./range_performance_hooks.cjs')(local('mods/better_placement'), {
    profile: flags.has('--range-performance-profile'),
  });
  if (probe === 'range_defend.gd') {
    // Feed controlled campaign data to the native plane without running campaign AI.
    const patch = local('mods/better_placement/patches/crossings.patch');
    fs.appendFileSync(patch, [
      '',
      '@id test_defend_campaign',
      '@target DefendLine.plane',
      '@match g.get("campaign")',
      '@replace (g.get_meta("bp_test_defend_campaign") if g.has_meta("bp_test_defend_campaign") else $original)',
      '',
    ].join('\n'));
    if (split) {
      const command = local('mods/better_placement/placement/split_facility.gd');
      const anchor = 'func _commit_area() -> void:';
      const source = read(command);
      if (source.split(anchor).length !== 2) throw Error('Missing PIT receipt test hook');
      write(command, source.replace(anchor, [
        anchor,
        '\tif tool != Tool.TANKPIT or net_mouse == null or not game.has_meta("bp_test_defend_campaign"):',
        '\t\t_test_defend_commit_area()',
        '\t\treturn',
        '\tvar closed := DEFEND_LINE.closed(game, _area_at(), team)',
        '\tvar before := budget()',
        '\tvar count: int = game.pits.size()',
        '\t_test_defend_commit_area()',
        '\tvar path := "user://p7-defend-order"',
        '\tvar file := FileAccess.open(path + ".tmp", FileAccess.WRITE)',
        '\tfile.store_var({"closed": closed, "before": before, "after": budget(), "count": game.pits.size() - count})',
        '\tfile.close()',
        '\tif DirAccess.rename_absolute(path + ".tmp", path) != OK:',
        '\t\tpush_error("P7 could not publish authoritative PIT receipt")',
        '',
        'func _test_defend_commit_area() -> void:',
      ].join('\n')));
    }
  }
  if (pitClip) {
    const mask = local('mods/better_placement/preview/range/mask.gd');
    const anchor = 'func _clip_pit_boxes(slot: Vector2i) -> void:';
    const source = read(mask);
    if (!source.includes(anchor)) throw Error('Missing pit clip timing hook');
    write(mask, source.replace(anchor, [
      anchor,
      '\tvar started := Time.get_ticks_usec()',
      '\t_test_clip_pit_boxes(slot)',
      '\tset_meta("test_pit_clip_us", Time.get_ticks_usec() - started)',
      '',
      'func _test_clip_pit_boxes(slot: Vector2i) -> void:',
    ].join('\n')));
  }
  if (split || rangeJobs || pitPreview) {
    // The window can have a current camera before the initial world replay.
    fixture = fixture.replace('g = api.get_game()', 'if split_setup(api): return\n\tg = api.get_game()')
      .replace('func press(label):\n\tfor i in 100:', 'func press(label):\n\tfor i in (600 if label == "SINGLE PLAYER" else 100):')
      .replace('for i in 500:', splitInflight || pitPreview || (rangeJobs && split) ? 'for i in 15000:' : 'for i in 5400:')
      .replace('return "" if units.size() else "No soldiers"', 'return ""');
    const entry = local('mods/better_placement/main.gd');
    write(entry, read(entry).replace('func _on_layer_added(node: Node) -> void:',
      'func _on_layer_added(node: Node) -> void:\n\tif node is CommandLayer or node is TacticalMap or node is SupplyNet or node is Arena:\n\t\tnode.set_meta("test_role", Role.keys()[_placement_role()])'));
  }
  if (rangePerformance) fixture = fixture.replace('await wait_frames(60)', 'await wait_frames(1)')
    .replace('button.pressed.emit()', 'if label == "START MATCH": perf_begin_us = Time.get_ticks_usec()\n\t\t\t\tbutton.pressed.emit()');
  if (splitRouteSave) {
    fixture = fixture.replace('var problem = await start_match()', [
      'var problem := ""',
      '\tif FileAccess.file_exists("user://crossing-roundtrip"):',
      '\t\tawait wait_frames(840)',
      '\telse:',
      '\t\tproblem = await start_match()',
    ].join('\n'));
  }
  if (selection === '--split-factory-save') {
    const entry = local('mods/better_placement/main.gd');
    const layerAdded = 'func _on_layer_added(node: Node) -> void:';
    write(entry, read(entry).replace(layerAdded, layerAdded +
      '\n\tif Engine.has_meta("test_split_factory_pending"):\n\t\tEngine.get_meta("test_split_factory_pending").call()'));
  }
  if (splitTower) {
    const entry = local('mods/better_placement/main.gd');
    const receive = 'func _receive_split_tower(tower: Tower, event: Array, supply: SupplyNet) -> Tower:';
    write(entry, read(entry).replace(receive, receive +
      '\n\ttower.set_meta("test_tower_event", [event.size(), event.size() == 6 and event[4] is Dictionary and event[4].has("bp_yaw"), event.back() is PackedInt32Array])'));
  }
  if (splitFob) {
    const entry = local('mods/better_placement/main.gd');
    const receive = 'func _receive_split_fob(fob: Fob, event: Array, supply: SupplyNet) -> Fob:';
    write(entry, read(entry).replace(receive, receive +
      '\n\tfob.set_meta("test_fob_event", [event.size(), event.size() == 8 and event[6] is Dictionary and event[6].has("bp_yaw"), event.back() is PackedInt32Array])'));
    const roads = local('mods/better_placement/world/roads.gd');
    const anchor = '\tvar rects := super._obstacles(from, to)';
    write(roads, read(roads).replace(anchor, anchor +
      '\n\trects.append_array(get_meta("test_fob_obstacles", []))'));
  }
  if (splitFactory) {
    const battle = local('mods/better_placement/placement/split_facility.gd');
    const entry = local('mods/better_placement/main.gd');
    const source = read(battle);
    const setup = '\tvar added := Callable()';
    const cleanup = '\t\tgame.remove_meta("bp_facility_turn")';
    if (source.split(setup).length !== 2 || source.split(cleanup).length !== 2)
      throw Error('Missing or ambiguous split factory commit instrumentation anchors');
    write(battle, source
      .replace(setup, [
        '\tvar capture_facility := not base and Engine.has_meta("test_factory_commit")',
        '\tvar count: int = game.supply.facilities.size() if capture_facility else 0',
        '\tvar reason := Facility.placement_error(game, _area_at(), team, CommandLayer.TOOL_FACILITY[tool]) if capture_facility else ""',
        setup,
      ].join('\n'))
      .replace(cleanup, [
        cleanup,
        '\tif capture_facility:',
        '\t\tEngine.get_meta("test_factory_commit").call(game, axis, reason, count)',
      ].join('\n')));
    const receive = 'func _receive_split_facility(facility: Facility, event: Array, supply: SupplyNet) -> Facility:';
    write(entry, read(entry).replace(receive, receive +
      '\n\tfacility.set_meta("test_fac_event", [event.size(), event.size() == 8 and event[6] is Dictionary and event[6].has("bp_yaw"), event.back() is PackedInt32Array])'));
  }
  if (split || rangeJobs || pitPreview || probe === 'follow.gd' || probe === 'placement.gd') {
    const command = local('mods/better_placement/preview/command.gd');
    fs.appendFileSync(command, [
      '', 'var _test_ground := Vector3.INF', '',
      'func _ground_under_mouse() -> Vector3:',
      '\treturn _test_ground if _test_ground.is_finite() else super._ground_under_mouse()',
      ''
    ].join('\n'));
  }
  if (pitPreview) {
    const command = local('mods/better_placement/preview/command.gd');
    const area = 'func _area_error(at: Vector3, pit_yaw := INF, bk_flip := -1) -> String:';
    const near = 'func _bf_near_pit(live: Rect2) -> Array:';
    const source = read(command);
    if (source.split(area).length !== 2 || source.split(near).length !== 2)
      throw Error('Missing PIT preview test hooks');
    write(command, source.replace(area, area +
      '\n\tif has_meta("test_pit_reason_reads"):' +
      '\n\t\tset_meta("test_pit_reason_reads", get_meta("test_pit_reason_reads") + 1)')
      .replace(near, near +
        '\n\tif has_meta("test_pit_near"):' +
        '\n\t\tset_meta("test_pit_near", get_meta("test_pit_near") + 1)'));
  }
  if (flags.has('--facility-sites')) {
    const warm = local('mods/better_placement/preview/range/facility_warm.gd');
    const apply = '\t\tfor row in height:';
    const warmCode = read(warm);
    if (warmCode.split(apply).length !== 2) throw Error('Missing facility reuse anchor');
    write(warm, warmCode.replace(apply, [
      '\t\tsource.set_meta("test_reads", source.get_meta("test_reads", 0) + 1)',
      apply,
    ].join('\n')));
  }
  if (flags.has("--facility-switch")) {
    const warm = local("mods/better_placement/preview/range/facility_warm.gd");
    const anchor = "func step(mask: BuildMask, until: int) -> void:";
    const source = read(warm);
    if (source.split(anchor).length !== 2) throw Error("Missing facility preheat test hook");
    write(warm, source.replace(anchor, anchor + "\n\tif has_meta(\"test_freeze_preheat\"):\n\t\treturn"));
  }
  if (rangeJobs && !['range_water_tools.gd', 'range_defend.gd', 'range_performance.gd'].includes(probe)) {
    const edge = local('mods/better_placement/preview/range/edge_view.gd');
    const upload = 'func _upload_texture(mask) -> void:';
    write(edge, read(edge).replace(upload, upload + '\n\tmask.set_meta("test_edge_pixels", _pixels.duplicate())'));
    const mask = local('mods/better_placement/preview/range/mask.gd');
    const script = read(mask);
    const anchor = '\t\tsuper._ask(cell)';
    if (script.split(anchor).length !== 2) throw Error('Missing range probe _ask anchor');
    write(mask, script.replace(anchor, [
      '\t\tif not _background and _tool == Tool.FOB:',
      '\t\t\tset_meta("test_native_asks", get_meta("test_native_asks", 0) + 1)',
      anchor,
    ].join('\n')));
  }
  const profile = local('Godot/app_userdata/Defilade');
  fs.mkdirSync(profile,{recursive:true});
  if (['routes.gd', 'upstream.gd', 'join.gd', 'road_planks.gd', 'follow.gd'].includes(probe) || inflight || splitInflight || pitPreview || bridges || rangeJobs || routeEndpoints) {
    write(path.join(profile, 'display.cfg'), '[reports]\nguide_seen=true\n');
    write(path.join(profile, 'help.cfg'), '[help]\nsupply_seen=true\n');
  }
  if (fourWay) write(path.join(profile, 'test-four-way'), '1');
  if (factoryOnly) write(path.join(profile, 'test-factory-only'), '1');
  fs.mkdirSync(local('mods/ai_test'), {recursive: true});
  write(local('mods/ai_test/mod.json'), JSON.stringify({
    id: 'ai_test', name: 'Local fixture', version: '1', priority: 999, entry: 'main.gd'
  }));
  write(local('mods/ai_test/main.gd'), fixture + '\n' + body);
  for (const phase of save ? ['save', 'restore'] : ['test']) {
    const splitSavePhase = splitRouteSave && phase === 'save' && !reverseRouteSave;
    const processMode = (reverseRouteSave && phase === 'save') || ((rangeJobs || pitPreview) && !split) ? 'one' : split ? 'two' : undefined;
    write(path.join(profile,'defiladese_config.json'),JSON.stringify({battle_process: processMode, mod_settings:{better_placement:{
      free_rotation: pitPreview ? !flags.has('--pit-preview-four-way') : splitTower ? !towerFourWay : splitFob ? !fobFourWay : splitFactory ? factoryFree : factoryOnly ? phase === 'restore' : !(fourWay && phase === 'restore'),
      building_ghost:previews && phase !== 'restore', placement_range:previews, range_fade:selection !== '--native-edge' && !flags.has('--no-fade')
    }}}));
    const log = local(phase + '.log');
    const run = cp.spawnSync(local('Defilade.exe'), [
      '--windowed', '--position', '-2500,-2500', '--resolution', '1280x720',
      '--audio-driver', 'Dummy', '--disable-vsync', '--fixed-fps', '60',
      '--quit-after', rangeJobs || pitPreview ? '22000' : splitInflight ? '50000' : split || inflight || bridges ? '11000' : '4600', '--log-file', log,
      ...(inflight || splitInflight || pitPreview || bridges || splitDynamics || rangeJobs || routeEndpoints ? ['--mapseed=173547560'] : [])
    ], {cwd: work, windowsHide: true, timeout: splitRouteSave ? 335000 : splitInflight ? 510000 : rangePerformance ? 330000 : 235000, stdio: 'ignore',
      env: {...process.env, APPDATA: work, SteamAppId: '5246700', SteamGameId: '5246700',
        BP_BRIDGES_VANILLA: vanilla ? '1' : '0'}});
    if (run.error) throw run.error;
    if (!fs.existsSync(log)) throw Error('No engine log, exit=' + run.status);
    const rows = read(log).split(/\r?\n/);
    const battleRows = (splitRouteSave ? splitSavePhase : split) ?
      read(path.join(profile, 'logs/battle.log')).split(/\r?\n/) : [];
    const errors = rows.concat(battleRows).filter(line => /ERROR:|Parse Error|\[ERROR\]|^EA_TEST FAIL/.test(line)
      && !line.startsWith('ERROR: Sentry: Failed to locate crash handler (crashpad) - backend disabled'));
    console.log(rows.filter(line => /^(\[version\]|EA_TEST |PROBE )/.test(line)).slice(-24).join('\n'));
    if (run.status !== 0 || errors.length || !rows.includes('EA_TEST PASS'))
      throw Error('exit=' + run.status + ', errors=' + errors.length + ', pass=' +
        rows.includes('EA_TEST PASS') + '\n' + errors.slice(0, 5).join('\n'));
    const saveSubject = routeSave ? 'routes' : 'factory';
    if (save && !rows.some(line => line.startsWith('PROBE ' + phase + 'd ' + saveSubject + ' ')))
      throw Error('Missing ' + phase + ' confirmation');
  }
  if (!keep) {
    if (fs.realpathSync(work) !== work || path.dirname(work) !== dev ||
        !path.basename(work).startsWith('.ea-test-')) throw Error('Unexpected cleanup path');
    fs.rmSync(work, {recursive: true});
    work = null;
  }
}

try { main(process.argv.slice(2)); }
catch (e) { console.error(e.message); process.exitCode = 1; }
if (work) console.error('Retained: ' + work);
