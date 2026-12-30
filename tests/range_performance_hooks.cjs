const fs = require('fs');
const path = require('path');

module.exports = function instrumentRangePerformance(mod, {profile = false} = {}) {
  function edit(relative, mutate) {
    const file = path.join(mod, relative);
    const source = fs.readFileSync(file, 'utf8').replaceAll('\r\n', '\n');
    fs.writeFileSync(file, mutate(source));
  }
  function replace(source, anchor, next, required = true) {
    if (!source.includes(anchor) && !required) return source;
    if (source.split(anchor).length !== 2) throw Error('Missing or ambiguous range performance hook: ' + anchor);
    return source.replace(anchor, () => next);
  }
  if (profile) {
    edit('main.gd', source => {
      const entry = 'func _measure(category: StringName):';
      return replace(source, entry, entry + `
	if _diagnostics == null and OS.get_thread_caller_id() == OS.get_main_thread_id() and Engine.has_meta("bp_range_perf_clock"):
		var clock = Engine.get_meta("bp_range_perf_clock")
		if clock.depth > 0:
			return clock.measure("range." + str(category))`);
    });
    // Only the worker writes these timestamps. Read after a successful locked
    // take or after join. Never access the main-thread clock on the worker.
    edit('preview/range/worker.gd', source => {
      const run = 'func run(tiles: Dictionary) -> void:';
      source = replace(source, run, `var perf_started_us := 0
var perf_ready_us := 0

${run}
	perf_started_us = Time.get_ticks_usec()`);
      const ready = '\t\t\t_ready[id] = data';
      return replace(source, ready, ready + `
			if perf_ready_us == 0:
				perf_ready_us = Time.get_ticks_usec()`);
    });
    edit('preview/range/edge_warm.gd', source => {
      const call = '\t\t_task = WorkerThreadPool.add_task(_sample.bind(_source, n, atlas.SIDE), false, "Placement edges")';
      source = replace(source, call, `		_perf_edge = {}
		if Engine.has_meta("bp_range_perf_clock"):
			var clock = Engine.get_meta("bp_range_perf_clock")
			_perf_edge = {"tool": atlas._tool, "team": atlas._team, "tiles": _tiles.size(),
				"dispatch_us": Time.get_ticks_usec(), "dispatch_stage": clock.stage}
			clock.edge_jobs.append(_perf_edge)
${call.replace('_sample.bind', '_perf_sample.bind')}
		if _task < 0:
			_perf_edge.failed = true`);
      const join = '\t\tWorkerThreadPool.wait_for_task_completion(_task)';
      if (source.split(join).length !== 3) throw Error('Expected two edge joins');
      return source.replaceAll(join, join + `
		if not _perf_edge.is_empty() and Engine.has_meta("bp_range_perf_clock"):
			_perf_edge.start_us = _perf_start
			_perf_edge.end_us = _perf_end
			_perf_edge.join_us = Time.get_ticks_usec()
			_perf_edge.join_stage = Engine.get_meta("bp_range_perf_clock").stage`) + `

var _perf_edge := {}
var _perf_start := 0
var _perf_end := 0

func _perf_sample(worker, n: int, stride: int) -> void:
	_perf_start = Time.get_ticks_usec()
	_sample(worker, n, stride)
	_perf_end = Time.get_ticks_usec()
`;
    });
    edit('preview/range/atlas.gd', source => {
      const dispatch = '\t_task = WorkerThreadPool.add_task(_worker.run.bind(tiles), false, "Better Placement range")';
      source = replace(source, dispatch, `	if Engine.has_meta("bp_range_perf_clock"):
		Engine.get_meta("bp_range_perf_clock").dispatched(_worker, _tool, _team, queued.size())
${dispatch}
	if _task < 0:
		_perf_return("failed")`);
      const take = '\t\tdata = _worker.take(id)';
      source = replace(source, take, take + `
		if not data.is_empty():
			_perf_return("take")`);
      const close = '\t\tWorkerThreadPool.wait_for_task_completion(_task)';
      source = replace(source, close, close + '\n\t\t_perf_return("close")');
      const drain = '\tvar results: Dictionary = _worker.drain()';
      return replace(source, drain, drain + `
	_perf_return("drain" if not results.is_empty() else "empty")`) + `

func _perf_return(path: String) -> void:
	if Engine.has_meta("bp_range_perf_clock"):
		Engine.get_meta("bp_range_perf_clock").returned(_worker, path, _retiring)
`;
    });
  }
  edit('preview/range/mask.gd', source => {
    for (const [signature, name] of [
      ['tick(delta: float) -> void:', 'tick'],
      ['idle_step(paused := false) -> bool:', 'idle'],
      ['_publish_move() -> void:', 'pre_draw'],
      ['_upload() -> void:', 'upload'],
      ['_publish_range() -> void:', 'base_upload'],
    ]) {
      const anchor = 'func ' + signature;
      const confirm = name === 'pre_draw' || name === 'upload' ? ', self' : '';
      source = replace(source, anchor, anchor +
        '\n\tvar _perf_clock = (Engine.get_meta("bp_range_perf_clock") if Engine.has_meta("bp_range_perf_clock") else null)' +
        '\n\tvar _perf_scope = _perf_clock.measure("' + name + '"' + confirm + ') if _perf_clock != null else null');
    }
    const upload = '\tvar _perf_scope = _perf_clock.measure("base_upload") if _perf_clock != null else null\n\tsuper._upload()';
    source = replace(source, upload, upload + '\n\tif _perf_clock != null: _perf_clock.uploaded(self, false)');
    const moving = '\t\t_walking = false\n\t\tsuper._upload()\n\t\t_walking = true';
    source = replace(source, moving, moving + '\n\t\tif _perf_clock != null: _perf_clock.uploaded(self, false)');
    const gate = '\treturn active > 0 and resolved * 4 >= active * 3 and _asked[center.y * _n + center.x] != 0';
    return replace(source, gate,
      '\tif _tool == Tool.TANKPIT and Engine.has_meta("bp_range_perf_clock"):\n' +
      '\t\tEngine.get_meta("bp_range_perf_clock").window(self, active, resolved, _asked[center.y * _n + center.x])\n' + gate, false);
  });
  edit('preview/range/edge_view.gd', source => {
    const anchor = 'func _upload_texture(mask) -> void:';
    source = replace(source, anchor, anchor +
      '\n\tvar _perf_clock = (Engine.get_meta("bp_range_perf_clock") if Engine.has_meta("bp_range_perf_clock") else null)');
    const grid = '\tmask._mat.set_shader_parameter("bp_grid", Vector3(_origin.x, _origin.y, _width))';
    return replace(source, grid, grid + '\n\tif _perf_clock != null: _perf_clock.uploaded(mask, true)');
  });
  edit('preview/range/large.gd', source => {
    const fort = 'func _fort(mask: BuildMask, pending: PackedInt32Array, pixels: PackedByteArray, stride: int, offset: Vector2i, index := 0, until := 0) -> int:';
    if (!source.includes(fort)) throw Error('Missing fort slice timing hook');
    source = replace(source, fort, fort +
      '\n\tvar _perf_clock = (Engine.get_meta("bp_range_perf_clock") if Engine.has_meta("bp_range_perf_clock") else null)' +
      '\n\tvar _perf_label := "fort_base" if _step == BuildMask.CELL_M else "fort_edge"' +
      '\n\tvar _perf_scope = _perf_clock.measure(_perf_label) if _perf_clock != null else null');
    if (!profile) return source;
    for (const [statement, kind] of [
      ['\t\t\t\tok = net.ground_y(Vector3(p.x, 0, p.y)) <= 0.1', 'ground_y'],
      ['\t\t\t\tok = not Terraces.rect_on_rock(Rect2(p + foot.position, foot.size), 0.5)', 'rock'],
      ['\t\t\t\tok = not _fort_water.ground_rock(Rect2(p + foot.position, foot.size))', 'rock'],
      ['\t\t\t\tvar water: int = _fort_water.basin_water(p)', 'water_index'],
      ['\t\t\t\t\tok = mask.command._area_error(Vector3(p.x, 0, p.y)) in ["", "NOT ENOUGH SUPPLY"]', 'water_full_review'],
    ]) {
      const indent = statement.match(/^\s+/)[0];
      const timer = 'probe_' + kind;
      source = replace(source, statement, indent + 'var ' + timer + ' := Time.get_ticks_usec() if _perf_clock != null else 0\n' +
        statement + '\n' + indent + 'if _perf_clock != null: _perf_clock.cell(_perf_label + ".' + kind +
        '", Time.get_ticks_usec() - ' + timer + ')', false);
    }
    return source;
  });
};
