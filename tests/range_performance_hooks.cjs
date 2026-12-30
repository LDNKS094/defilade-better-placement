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
