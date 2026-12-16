import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { once } from 'node:events';
import { Script } from 'node:vm';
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

async function dataFor(name) {
  const html = await source('docs/' + name + '.html');
  return JSON.parse(html.match(/<script [^>]*type="application\/json"[^>]*>(.*?)<\/script>/s)[1]);
}

test('every product with usable notes links to existing planned features', async () => {
  const stages = await dataFor('versions');
  const rows = stages.flatMap(s => s.branches.flatMap(b => b.rows));
  const tagNames = new Map(rows.map(r => [r.tag, r.change]));
  assert.equal(tagNames.size, rows.length);
  const leads = await dataFor('competitors');
  const research = await source('research/README.md');
  const count = leads.reduce((sum, r) => sum + r.features.length, 0);
  assert.ok(research.includes(leads.length + ' 条线索'));
  assert.ok(research.includes(count.toLocaleString('en-US') + ' 条描述'));
  const mapping = new Map((await source('research/coverage.tsv')).trim().split('\n').map(line => line.split('\t')));
  assert.equal(mapping.size, leads.length);
  for (const lead of leads) {
    const tags = Object.keys(lead.targets);
    assert.equal(Boolean(tags.length), Boolean(lead.features.length), lead.name);
    assert.equal(mapping.get(lead.name), tags.join(' ') || '待核');
    for (const tag of tags) {
      assert.equal(lead.targets[tag], tagNames.get(tag), lead.name + ' ' + tag);
    }
  }
  assert.deepEqual(leads.filter(r => !r.features.length).map(r => r.name), ['美芽（名称待核）']);
});

test('flow index, progress and PRD agree on stage, group and feature counts', async () => {
  const stages = await dataFor('versions');
  const groups = stages.flatMap(s => s.branches);
  const flows = await source('docs/flows.md');
  const progress = await source('docs/PROGRESS.md');
  const prd = await source('docs/PRD.md');
  assert.deepEqual([...flows.matchAll(/versions\.html#(v\d+\.\d+)\)/g)].map(m => m[1]), groups.map(b => b.id));
  const rows = groups.flatMap(b => b.rows);
  assert.ok(prd.includes(groups.length + ' 组功能和 ' + rows.length + ' 项'));
  for (const s of stages) {
    const counts = ' | ' + s.branches.length + ' | ' + s.branches.flatMap(b => b.rows).length + ' |';
    assert.ok(progress.includes('versions.html#' + s.id + ')' + counts), s.id);
    assert.ok(prd.includes('| ' + s.id + ' ' + s.name + counts), s.id);
  }
  assert.match(rows.find(r => r.tag === 'v0.1.12').check, /父母继续协助/);
  assert.match(rows.find(r => r.tag === 'v0.1.13').check, /结束代管/);
  assert.match(rows.find(r => r.tag === 'v9.1.2').check, /未收礼也能开始/);
});

test('all offline preview scripts parse as JavaScript', async () => {
  for (const page of ['index', 'docs/members', 'docs/journey', 'docs/competitors', 'docs/versions']) {
    const html = await source(page + '.html');
    const scripts = [...html.matchAll(/<script>(.*?)<\/script>/gs)];
    assert.ok(scripts.length, page);
    for (const [, script] of scripts) new Script(script, { filename: page });
  }
});
