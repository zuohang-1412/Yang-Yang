import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { once } from 'node:events';
import { test } from 'node:test';

const source = path => readFile(new URL('../' + path, import.meta.url), 'utf8');

test('preview opens the same four pages from the project root and docs', {timeout: 10000}, async t => {
  const child = spawn(process.execPath, ['tools/preview.mjs', '--port', '0'], {
    cwd: new URL('../', import.meta.url),
    stdio: ['ignore', 'pipe', 'inherit'],
  });
  t.after(() => child.kill());
  const [output] = await once(child.stdout, 'data');
  const base = output.toString().match(/http:\/\/127\.0\.0\.1:\d+/)[0];
  const board = await source('docs/versions.html');
  for (const path of ['/', '/index.html', '/docs', '/docs/', '/docs/index.html']) {
    const response = await fetch(base + path);
    assert.equal(response.status, 200, path);
    assert.equal(await response.text(), board, path);
  }
  const index = await source('index.html');
  for (const name of ['versions.html', 'members.html', 'journey.html', 'competitors.html']) {
    assert.ok(index.includes('./docs/' + name));
    const expected = await source('docs/' + name);
    for (const prefix of ['/', '/docs/']) {
      const response = await fetch(base + prefix + name + '?preview=1');
      assert.equal(response.status, 200);
      assert.match(response.headers.get('content-type'), /text\/html/);
      assert.equal(await response.text(), expected);
    }
  }
  for (const path of ['/.git/config', '/README.md', '/tools/preview.mjs', '/docs/missing.html']) {
    assert.equal((await fetch(base + path)).status, 404, path);
  }
});

test('board retains every roadmap tag, feature and acceptance check in its group', async () => {
  const markdown = await source('ROADMAP.md');
  const html = await source('docs/versions.html');
  const stages = JSON.parse(html.match(/<script type="application\/json" id="data">(.*?)<\/script>/s)[1]);
  const rows = [];
  for (const stage of stages) {
    assert.ok(markdown.includes('## ' + stage.id + ' · ' + stage.name + '\n\n' + stage.goal));
    for (const group of stage.branches) {
      assert.ok(group.id.startsWith(stage.id + '.'));
      assert.ok(markdown.includes('### ' + group.id + ' · ' + group.name));
      for (const {tag, change, check} of group.rows) {
        assert.ok(tag.startsWith(group.id + '.'));
        rows.push('| ' + tag + ' | ' + change + ' | ' + check + ' |');
      }
    }
  }
  assert.deepEqual(rows, markdown.split('\n').filter(line => line.startsWith('| v')));
  assert.ok(rows.length > 0);
});
