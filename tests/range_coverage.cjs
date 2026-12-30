'use strict';
const fs = require('fs'), path = require('path');

// Check named BP paths here. CommandLayer owns the native facility table.
const tools = source => new Set(Array.from(source.replace(/#.*/g, '')
  .matchAll(/\bTool\.([A-Z][A-Z_0-9]*)\b/g), match => match[1]));

module.exports = function checkRangeCoverage() {
  const mod = path.resolve(__dirname, '../better_placement');
  const dir = path.join(mod, 'preview/range');
  const read = file => fs.readFileSync(file, 'utf8');
  const required = tools(read(path.join(mod, 'tools.gd')));
  // Site/line rendering only. If a range script starts using one, include it.
  for (const name of ['NETTING', 'SANDBAGS', 'SHAFT']) required.delete(name);
  for (const file of fs.readdirSync(dir).filter(file => file.endsWith('.gd'))) {
    for (const name of tools(read(path.join(dir, file)))) required.add(name);
  }
  const probe = read(path.join(__dirname, 'range_performance.gd')).replace(/#.*/g, '');
  const list = /const\s+RANGE_TOOLS\s*:=\s*\[([^\]]*)\]/.exec(probe);
  if (!list || !/for\s+tool\s+in\s+RANGE_TOOLS\s*:/.test(probe))
    throw Error('Missing range performance tool loop');
  const covered = tools(list[1]);
  const missing = [...required].filter(name => !covered.has(name));
  if (missing.length) throw Error('Missing range performance cases: ' + missing.sort().join(', '));
};
