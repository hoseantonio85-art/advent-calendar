// Isolated fixture for the Android debug target. Never writes production files.
const {createHash} = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const {ROOT, projectFlutter} = require('./content.cjs');
const {baseline} = require('./content-test-fixtures.cjs');
const file = path.join(ROOT, 'build', 'remote-content-demo', 'calendar.json');
const mode = process.argv[2];

if (mode === 'serve') {
  http.createServer((request, response) => {
    if (request.method !== 'GET' || request.url !== '/calendar.json') {
      response.writeHead(404).end();
      return;
    }
    let body;
    try { body = fs.readFileSync(file); }
    catch { response.writeHead(503).end(); return; }
    const etag = '"' + createHash('sha256').update(body).digest('hex') + '"';
    if (request.headers['if-none-match'] === etag) {
      response.writeHead(304, {etag}).end();
      return;
    }
    response.writeHead(200, {
      etag,
      'content-type': 'application/json; charset=utf-8',
      'content-length': body.length,
      'cache-control': 'no-cache',
    }).end(body);
  }).listen(8765, '127.0.0.1', () => console.log('Fixture ready: http://127.0.0.1:8765/calendar.json'));
} else if (['baseline', 'update', 'invalid'].includes(mode)) {
  const version = Number(process.argv[3]);
  if (mode !== 'invalid' && (!Number.isInteger(version) || version < 2)) {
    throw new Error('Choose a fixture version ≥ 2, increasing it for every valid change.');
  }
  const editor = structuredClone(baseline);
  if (mode !== 'invalid') editor.contentVersion = version;
  if (mode === 'update') {
    const event = editor.days.find(day => day.date === '2026-12-14').event;
    event.time = '19:15';
    event.desc += '\n\nИзменение из локального тестового источника.';
  }
  const content = mode === 'invalid' ? '{"invalid":' : JSON.stringify(projectFlutter(editor), null, 2) + '\n';
  fs.mkdirSync(path.dirname(file), {recursive:true});
  fs.writeFileSync(file + '.tmp', content);
  fs.renameSync(file + '.tmp', file);
  console.log('Updated local fixture only:', mode);
} else {
  throw new Error('Usage: node tools/remote-content-demo.cjs serve|baseline VERSION|update VERSION|invalid');
}
