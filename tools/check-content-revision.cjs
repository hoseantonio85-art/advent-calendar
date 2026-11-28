const {execFileSync} = require('node:child_process');
const {isDeepStrictEqual} = require('node:util');
const {ROOT, orderedDays, readContent} = require('./content.cjs');

function checkRevision(before, after) {
  const priorVersion = before.contentVersion ?? 0;
  if (!Number.isInteger(priorVersion) || priorVersion < 0) {
    throw new Error('Invalid contentVersion on the base revision');
  }
  const changed = !isDeepStrictEqual(orderedDays(before), orderedDays(after)) ||
    !isDeepStrictEqual(before.assets, after.assets);
  if (after.contentVersion < priorVersion || (changed && after.contentVersion === priorVersion)) {
    throw new Error('Increase master-source contentVersion before publishing changes or a rollback.');
  }
}

if (require.main === module) {
  const base = process.argv[2];
  if (!/^[0-9a-f]{40}$/.test(base ?? '')) throw new Error('Expected the Git SHA of the deployment base');
  if (!/^0+$/.test(base)) {
    const before = JSON.parse(execFileSync('git', ['show', base + ':content/calendar_2026.json'],
      {cwd:ROOT, encoding:'utf8'}));
    checkRevision(before, readContent());
  }
  console.log('PASS: content revision is monotonic');
}

module.exports = {checkRevision};
