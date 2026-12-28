import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { once } from 'node:events';
import { Script } from 'node:vm';
import { test } from 'node:test';

const source = path => readFile(new URL('../' + path, import.meta.url), 'utf8');

test('preview opens the same six pages from the project root and docs', {timeout: 10000}, async t => {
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
  for (const name of ['versions.html', 'members.html', 'journey.html', 'competitors.html', 'competitor-review.html', 'prototype.html']) {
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
      for (const {tag, release, change, check} of group.rows) {
        assert.ok(tag.startsWith(group.id + '.'));
        rows.push('| ' + release + ' | ' + tag + ' | ' + change + ' | ' + check + ' |');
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

test('board counts only versions recorded in the changelog', async () => {
  const changelog = await source('CHANGELOG.md');
  const tags = [...changelog.matchAll(/^## (v\d+\.\d+\.\d+) /gm)].map(m => m[1]);
  const stages = await dataFor('versions');
  const rows = stages.flatMap(s => s.branches.flatMap(b => b.rows));
  assert.deepEqual(rows.filter(r => r.accepted).map(r => r.release).sort(), tags.sort());
  assert.ok((await source('docs/versions.html')).includes('正式验收 <b>' + tags.length + '</b> 项'));
  const total = tags.length + ' / ' + rows.length;
  assert.ok((await source('docs/PROGRESS.md')).includes('正式验收 ' + total + '，'));
  const progress = await source('docs/PROGRESS.md');
  const counts = stages.map(stage => {
    const items = stage.branches.flatMap(b => b.rows);
    return [stage.id, stage.branches.length, items.length, items.filter(r => r.accepted).length];
  });
  counts.push(['合计', stages.flatMap(s => s.branches).length, rows.length, tags.length]);
  const table = [...progress.matchAll(/^\| (?:\[.*?\]\(versions\.html#(v\d+)\)|(合计)) \| (\d+) \| (\d+) \| (\d+) \|/gm)];
  assert.deepEqual(table.map(([, id, sum, groups, planned, done]) =>
    [id ?? sum, Number(groups), Number(planned), Number(done)]), counts);
  assert.ok((await source('docs/HANDOFF.md')).includes('应用验收 ' + total + '，'));
  assert.ok((await source('docs/PRD.md')).includes('正式应用验收 ' + total + '，'));
});

test('release numbers preserve legacy tags and follow milestone order below 1.0', async () => {
  const rows = (await dataFor('versions')).flatMap(s => s.branches.flatMap(b => b.rows));
  const releases = new Map(rows.map(r => [r.tag, r.release]));
  assert.equal(new Set(releases.values()).size, rows.length);
  const html = await source('docs/versions.html');
  const batches = JSON.parse(html.match(/<script type="application\/json" id="dates">(.*?)<\/script>/s)[1]);
  const order = batches.flatMap(b => b.tags);
  for (const id of order.slice(0, 18)) assert.equal(releases.get(id), id);
  assert.equal(releases.get('v0.5.0'), 'v0.4.3');
  assert.equal(releases.get('v0.5.1'), 'v0.4.4');
  assert.equal(releases.get('v1.0.0'), 'v0.6.11');
  for (const [i,b] of batches.slice(3).entries()) {
    b.tags.forEach((id,j) => assert.equal(releases.get(id), 'v0.' + (5+i) + '.' + j));
  }
  for (const v of releases.values()) assert.match(v, /^v0\.[0-9]+\.[0-9]+$/);
});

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

test('review preserves every source description and resolves all merged items and proposals', async () => {
  const {leads, features, proposals, roadmap} = await dataFor('competitor-review');
  const original = await dataFor('competitors');
  assert.equal(Object.keys(leads).length, original.length);
  const byLead = new Map();
  for (const row of features) {
    if (!byLead.has(row[1])) byLead.set(row[1], []);
    byLead.get(row[1]).push(row);
  }
  for (const [[id, , group, name, status], idea, note, sources] of Object.values(leads)) {
    const r = original.find(item => item.name === name);
    assert.deepEqual([group, status, idea, note, sources], [r.group, r.status, r.idea, r.note, r.sources]);
    assert.deepEqual((byLead.get(id) || []).map(row => row[3]), r.features, name);
  }
  const items = new Map(features.map(row => [row[0], row]));
  assert.equal(items.size, 3070);
  const used = new Set();
  for (const [id, , , , status, result, base, parent, tags, , proposal] of features) {
    assert.equal(status !== '公开资料', result === '资料不足待核实', id);
    if (parent !== '—') {
      assert.equal(result, '重复能力合并', id);
      assert.equal(items.get(parent)[5], base, id);
      assert.equal(items.get(parent)[8], tags, id);
    }
    if (tags !== '—') for (const tag of tags.split(' ')) assert.ok(roadmap[tag], id);
    if (proposal !== '—') used.add(proposal);
  }
  assert.deepEqual(used, new Set(proposals.map(row => row[0])));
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
  for (const page of ['index', 'docs/members', 'docs/journey', 'docs/competitors', 'docs/competitor-review', 'docs/versions', 'docs/prototype']) {
    const html = await source(page + '.html');
    const scripts = [...html.matchAll(/<script>(.*?)<\/script>/gs)];
    assert.ok(scripts.length, page);
    for (const [, script] of scripts) new Script(script, { filename: page });
  }
});

test('every feature has one delivery slot and all dependencies precede their use', async () => {
  const html = await source('docs/versions.html');
  const batches = JSON.parse(html.match(/<script type="application\/json" id="dates">(.*?)<\/script>/s)[1]);
  const plan = (await dataFor('versions')).flatMap(s => s.branches.flatMap(b => b.rows.map(r => r.tag)));
  const order = batches.flatMap(b => b.tags);
  assert.deepEqual([...order].sort(), [...plan].sort());
  assert.equal(new Set(order).size, order.length);
  const ids = batches.map(b => b.id);
  assert.ok(ids.indexOf('M16') >= 0 && ids.indexOf('M16') < ids.indexOf('X01') && ids.indexOf('X01') < ids.indexOf('X04'));
  assert.equal(order.length, 376);
  const spec = JSON.parse(await source('docs/batches.json'));
  assert.equal(spec.batches.reduce((days, b) => days + (b.days || 0), 0), 866);
  const progress = await source('docs/PROGRESS.md');
  const prd = await source('docs/PRD.md');
  let start = new Date(spec.reviewStart);
  const date = d => d.toISOString().slice(0, 10);
  assert.equal(batches.length, spec.batches.length);
  for (const [idx,b] of batches.entries()) {
    const raw = spec.batches[idx];
    const weeks = idx ? Math.ceil(raw.days / spec.weeklyDays) : spec.reviewWeeks;
    assert.equal(b.id, raw.id);
    assert.equal(b.count, b.tags.length);
    assert.equal(b.start, date(start));
    assert.equal(b.weeks, weeks);
    start.setUTCDate(start.getUTCDate() + weeks * 7);
    assert.equal(b.end, date(new Date(start.getTime() - 86400000)));
    assert.ok(progress.includes([b.id,b.name,b.start,b.end,weeks,raw.days || '单列准备',b.count,b.owner].join(' | ')), b.id);
    assert.ok(prd.includes([b.id,b.name,b.count].join(' | ')) && prd.includes(b.end), b.id);
  }
  for (const [a,b] of [['v1.11.0','v1.11.1'],['v1.11.1','v1.6.5'],['v1.8.7','v1.10.0'],
    ['v2.4.3','v2.5.5'],['v2.5.5','v2.4.1'],['v2.5.5','v2.5.0'],['v4.10.0','v4.2.2'],
    ['v1.15.3','v1.16.4'],['v1.17.0','v1.17.1'],['v1.17.1','v1.18.2'],
    ['v2.6.3','v7.3.0'],['v5.2.2','v5.2.1']]) {
    assert.ok(order.indexOf(a) >= 0 && order.indexOf(a) < order.indexOf(b), a + ' before ' + b);
  }
});

test('offline schedule opens a batch, an exact tag and a stage without losing coverage', async () => {
  const html = await source('docs/versions.html');
  const nodes = new Map();
  function getElementById(id) {
    if (!nodes.has(id)) nodes.set(id, {
      options: [], add(o) { this.options.push(o); }, contains: () => false,
      querySelector: () => null, scrollIntoView() {},
    });
    return nodes.get(id);
  }
  for (const [,id,data] of html.matchAll(/<script type="application\/json" id="(data|dates)">(.*?)<\/script>/gs)) {
    getElementById(id).textContent = data;
  }
  const events = {}, location = { hash:'#schedule' };
  const document = {getElementById, addEventListener() {}, querySelector: () => ({getBoundingClientRect: () => ({top:10})})};
  const window = {addEventListener(k, fn) { events[k] = fn; }};
  const js = html.match(/<script>(.*?)<\/script>/s)[1];
  new Script(js).runInNewContext({location,document,window,requestAnimationFrame: fn=>fn(),Option:class {constructor(_,v){this.value=v;}}});
  assert.equal(getElementById('schedule').open,true);
  const links = [...getElementById('batches').innerHTML.matchAll(/href="#(v[\d.]+)"/g)].map(m=>m[1]);
  assert.deepEqual(links, JSON.parse(getElementById('dates').textContent).flatMap(b=>b.tags));
  location.hash='#S06'; events.hashchange();
  assert.equal(getElementById('decisions').open,true);
  assert.equal(getElementById('S06').open,true);
  assert.equal(getElementById('schedule').open,false);
  location.hash='#M07'; events.hashchange();
  assert.equal(getElementById('decisions').open,false);
  assert.equal(getElementById('M07').open,true);
  location.hash='#v1.10.2'; events.hashchange();
  assert.equal(getElementById('schedule').open,false);
  assert.match(getElementById('versions').innerHTML,/href="#M07"/);
  assert.equal(getElementById('summary').textContent,'找到 1 项');
  location.hash='#v0.5.0'; events.hashchange();
  assert.match(getElementById('versions').innerHTML,/在另一个家沿用孩子档案/);
  for (const [release, batch] of [['v0.4.3','M02'],['v0.5.0','M03']]) {
    getElementById('search').value=release;
    getElementById('search').oninput();
    assert.equal(getElementById('summary').textContent,'找到 1 项');
    assert.ok(getElementById('versions').innerHTML.includes('href="#'+batch+'"'));
  }
  location.hash='#v0'; events.hashchange();
  assert.match(getElementById('versions').innerHTML,/我的助手与个人偏好/);
});

test('all product decisions and storage safeguards reach the offline board', async () => {
  const review = await source('docs/review.md');
  const html = await source('docs/versions.html');
  const ids = [...review.matchAll(/^\| ([DS]\d{2}) .+?已确认 A/gm)].map(m => m[1]);
  assert.equal(new Set(ids).size, 18);
  assert.deepEqual([...html.matchAll(/<details class="decision" id="([DS]\d{2})">/g)].map(m => m[1]), ids.sort());
  const cases = [...review.matchAll(/^\| ([ABCEFG]\d{2}) [^|]*\|/gm)].map(m => m[1]);
  assert.equal(cases.length, 58);
  assert.equal(new Set(cases).size, cases.length);
  const done = [...review.matchAll(/^## ([A-Z]\d{2}) 实测$/gm)].map(m => m[1]);
  assert.equal(new Set(done).size, done.length);
  assert.ok(done.every(id => cases.includes(id)));
  assert.ok(html.includes(`跨阶段案例已实测 ${done.length} / ${cases.length}，待实测 ${cases.length - done.length} 个`));
  for (const file of ['PROGRESS', 'PRD', 'HANDOFF']) {
    assert.ok((await source('docs/' + file + '.md')).includes(`${done.length} / ${cases.length}`), file);
  }
  assert.equal(cases.filter(id => id.startsWith('G')).length, 8);
  const groups = new Set((await dataFor('versions')).flatMap(s => s.branches.map(b => b.id)));
  for (const [, id, body] of html.matchAll(/<details class="decision" id="([DS]\d{2})">(.*?)<\/details>/gs)) {
    const links = [...body.matchAll(/href="#(v[\d.]+)"/g)].map(m => m[1]);
    assert.ok(links.length && links.every(group => groups.has(group)), id);
    assert.match(body, /查看验收案例/, id);
  }
  const storage = html.match(/id="S06">(.*?)<\/details>/s)[1];
  for (const term of ['5 GB','月付','年付','智能存储管理','50 GB','200 GB','G08','90 天','v1.16','NAS']) assert.ok(storage.includes(term), term);
  assert.match(review, /降级生效后才计算 90 天/);
  assert.match(review, /任何涉及删除原件的操作必须本人确认/);
});

test('review prototype keeps the six routes and isolates family members in the demo', async () => {
  const html = await source('docs/prototype.html');
  const board = await source('docs/versions.html');
  assert.match(board, /href="prototype.html#review"/);
  assert.ok(html.includes("default-src 'none'"));
  const code = html.match(/<script>(.*?)<\/script>/s)[1];
  const element = { addEventListener() {}, classList:{remove() {}}, open:false };
  const scope = {
    document:{querySelector:() => element, querySelectorAll:() => [], body:element, addEventListener(){}},
    window:{addEventListener(){}}, location:{hash:'#home'}, assert
  };
  new Script(code, {filename:'prototype.html'}).runInNewContext(scope);
  new Script(`
    assert.equal(routes.length, 6);
    assert.equal(S.timeFirst.he, false);
    assert.equal(S.timeFirst.yuan, false);
    S.timeFirst.he=true;
    assert.match(homePage(), /stories-first/);
    S.user='yuan';
    assert.doesNotMatch(homePage(), /stories-first/);
    personalPreview='b';
    assert.match(personalDay(), /幼儿园接豆豆/);
    assert.doesNotMatch(personalDay(), /绿植浇水/);
    S.user='he';
    assert.match(homePage(), /stories-first/);
    assert.doesNotMatch(personalDay(), /幼儿园接豆豆/);
    personalPreview='a';
    assert.equal(personalDay(),'');
    personalPreview='';
    S=start();
    for (const [id] of routes) {
      page=id;
      render();
      assert.ok($('#app').innerHTML.includes('class="navbtn active" data-page="'+id+'"'), id);
    }
    assert.ok(personalPage().indexOf('私人手记') < personalPage().indexOf('我的目标'));
    for (const label of ['我的目标','我的成长','我的人生足迹','写给未来的自己','个人数据中心']) {
      assert.ok(personalPage().includes(label),label);
    }
    const entry={kind:'growth',id:90,title:'私人技能',day:today};
    S.life.he.push(entry);
    S.bio.he='小禾的私人简介';
    assert.equal(lifeItems('path').includes(entry),false);
    entry.milestone=true;
    assert.ok(lifeItems('path').includes(entry));
    assert.equal(lifeItems('path')[0],entry);
    entry.milestone=false;
    assert.ok(lifeItems('growth').includes(entry));
    assert.ok(!lifeItems('path').includes(entry));
    assert.doesNotMatch(homePage()+stream(),/私人技能|小禾的私人简介/);
    const letter=lifeItems('letter')[0];
    assert.ok(!lifeStatus(letter).includes(letter.body));
    S.user='yuan';
    assert.doesNotMatch(personalPage(),/小禾的私人简介/);
    assert.ok(!lifeItems('growth').includes(entry));
    assert.ok(!lifeItems('letter').includes(letter));
    S.user='he';
    S.family.members.grandma='pending';
    familyPreview='a';
    assert.match(familyPage(),/3 位家人 · 2 个账号/);
    assert.match(familyPage(),/fam-tree/);
    familyPreview='b';
    assert.match(familyPage(),/fam-roster/);
    assert.match(familyPage(),/姥姥 · 等待回应/);
    S.family.members.grandma='joined';
    assert.match(familyPage(),/4 位家人 · 3 个账号/);
    assert.match(familyPage(),/妈妈 · 仅加入家庭/);
    S.family.care.grandma={state:'off'};
    assert.match(familyPage(),/妈妈 · 照护已撤销/);
    S.user='yuan';
    assert.doesNotMatch(familyPage(),/照护已撤销|核对授权/);
    familyPreview='';
    S=start();
    assert.ok(!lifeItems('growth').includes(entry));
    assert.equal(S.bio.he,'');
    assert.match(familyPage(),/data-variant="a" aria-pressed="true"/);
    assert.match(familyPage(),/家庭权限中心/);
    S.family.members.grandma='joined';
    S.family.sibling=true;
    assert.match(familyPage(),/5 位家人 · 3 个账号/);
    for(const [user,label] of [['yuan','岳母'],['he','妈妈']]){
      S.user=user;
      for(const view of ['a','b']){
        familyPreview=view;
        const html=familyPage();
        assert.doesNotMatch(html,/kin-center|为中心|视角中心/);
        assert.ok(html.includes(label));
        assert.equal(kinLabel('grandma'),label);
        assert.equal(kinLabel(user),'我');
        assert.equal(kinLabel('dou'),'孩子');
      }
    }
    familyPreview='';
    const saved=S.logs.find(r=>r.id===8);
    assert.ok(milestones().includes(saved));
    saved.share=false;
    assert.ok(!milestones().includes(saved));
    saved.share=true;
    saved.deleted=true;
    assert.ok(!milestones().includes(saved));
    for(const space of ['he','yuan']){
      S.family.space=space;
      assert.ok(!familyIds().includes('dou'));
      assert.ok(milestones().length>0);
      assert.ok(milestones().every(r=>S.family.albums[space].includes(r)));
      assert.doesNotMatch(familyPage(),/豆豆|芽芽|照护授权|kin-center|为中心/);
    }
    S.family.albums.yuan[0].revoked=true;
    assert.ok(!milestones().includes(S.family.albums.yuan[0]));
    S=start();
    assert.equal(S.family.space,'home');
    assert.doesNotMatch(familyPage(),/kin-center|为中心|视角中心/);
    assert.equal(S.family.sibling,false);
    assistantPreview='a';
    assert.match(assistantPage(),/bot-ideas/);
    assistantPreview='b';
    assert.match(assistantPage(),/明天 15:00 去公园/);
    assistantPreview='';
    assert.notEqual(S.bots.he,S.bots.yuan);
    assert.equal(spokenTime('改到明天下午三点半'),'15:30');
    assert.equal(spokenTime('明天 09:30 去公园'),'09:30');
    assert.equal(taskTitle('明天 09:30 去公园'),'去公园');
    assert.equal(planParts('去公园，然后买水果').length,2);
    assert.ok(inQuietHours(myBot(),'23:00'));
    assert.ok(inQuietHours(myBot(),'06:59'));
    assert.ok(!inQuietHours(myBot(),'07:00'));
    assert.equal(careCard(),'');
    myBot().care=true;
    assert.match(careCard(),/自己的待办/);
    S.coord={by:'he',to:'yuan',state:'pending'};
    S.user='yuan';
    assert.match(coopStatus(),/小禾想了解/);
    assert.equal(careCard(),'');
    S=start();
    assert.equal(S.coord,null);
    subject='dou';query='书包';
    for(const mode of ['a','b']){
      timelinePreview=mode;
      assert.match(stream(),/第一次背起小书包/);
      assert.doesNotMatch(stream(),/第一次放风筝/);
    }
    timelinePreview='';subject='all';query='';
    assert.match(timelinePage(),/data-variant="a" aria-pressed="true"/);
    assert.match(timelinePage(),/时光工具/);
    const school=S.logs.find(r=>r.id===7);
    assert.equal(lifeStage(school),'幼儿园');
    assert.equal(lifeStage(S.logs.find(r=>r.id===8)),'出生');
    assert.ok(anniversaryStories().some(r=>r.id===9));
    storyPrefs().muted.push(9);
    assert.ok(!anniversaryStories().some(r=>r.id===9));
    assert.ok(logs().some(r=>r.id===9));
    assert.ok(memoirRows('all').every(r=>r.by===S.user));
    assert.ok(!memoirRows('all').some(r=>r.id===9));
    storyPrefs().places[7]='学校';
    storyPrefs().first.push(7);
    assert.equal(voicesFor(school).length,1);
    S.user='yuan';
    assert.equal(storyPrefs().places[7],undefined);
    assert.ok(!storyPrefs().first.includes(7));
    assert.ok(anniversaryStories().some(r=>r.id===9));
    assert.ok(!memoirRows('all').includes(school));
    school.share=false;
    assert.equal(voicesFor(school).length,0);
    detachVoices(school.id);
    school.share=true;
    assert.equal(voicesFor(school).length,0);
    assert.ok(S.voices.some(v=>v.by==='yuan'&&!v.shared));
    S=start();
    storagePreview='a';
    const capacityFirst=storagePage();
    assert.ok(capacityFirst.indexOf('个人云空间')<capacityFirst.indexOf('设备和备份'));
    storagePreview='b';
    const backupFirst=storagePage();
    assert.ok(backupFirst.indexOf('设备和备份')<backupFirst.indexOf('个人云空间'));
    storagePreview='';
    const mineOnly={id:101,t:'私密内容',by:'he',who:'dou',day:today,at:'09:00',text:'测试',share:false};
    S.logs.push(mineOnly);
    assert.ok(stream().includes('私密内容'));
    S.user='yuan';
    assert.ok(!stream().includes('私密内容'));
    mineOnly.share=true;
    assert.ok(stream().includes('私密内容'));
    mineOnly.share=false;
    assert.ok(!stream().includes('私密内容'));
    timelinePreview='b';
    assert.ok(!stream().includes('私密内容'));
    timelinePreview='';
    const t={by:'he',to:'yuan',id:102,t:'周末出行',day:tomorrow,at:'16:00',private:true,invite:'pending'};
    S.tasks.push(t);
    assert.equal(invitations().length,1);
    assert.ok(!visibleTasks().includes(t));
    t.invite='withdrawn';
    assert.equal(invitations().length,0);
    assert.ok(canInvite(t));
    assert.ok(!visibleTasks().includes(t));
    assert.equal(recordTitle({t:'',text:'编辑后的正文'}),'编辑后的正文');
    assert.notEqual(S.disk.he,S.disk.yuan);
  `).runInNewContext(scope);
});

test('data center keeps one backup state across views and isolates each account', async () => {
  const html = await source('docs/prototype.html');
  const code = html.match(/<script>(.*?)<\/script>/s)[1];
  const element = { addEventListener() {}, classList:{remove(){},add(){}}, open:false, focus(){}, showModal(){} };
  const scope = {
    document:{querySelector:()=>element, querySelectorAll:()=>[], body:element, addEventListener(){}},
    window:{addEventListener(){}}, location:{hash:'#storage'}, assert, clearTimeout(){}, setTimeout(){}
  };
  new Script(code, {filename:'prototype.html'}).runInNewContext(scope);
  new Script(`
    const disk = (key,user=S.user) => storageAction('disk-'+key,{dataset:{diskUser:user}});
    const state=S.disk.he;
    const initial=storagePage();
    assert.match(initial,/data-variant="b" aria-pressed="true"/);
    for(const key of ['audit','devices','policy','restore','vault','port'])assert.ok(initial.includes('data-act="disk-'+key+'"'));
    assert.equal(diskRecovery(state).count,3);
    disk('computer');disk('protect-ok');
    assert.equal(state.photosSafe,false);
    disk('computer');disk('protect-ok');
    assert.equal(diskRecovery(state).count,6);
    assert.equal(diskFindings(state).length,0);
    disk('computer');
    assert.equal(diskRecovery(state).count,3);
    disk('computer');disk('policy-confirm');
    assert.equal(state.photo,'个人云');
    disk('policy-ok');
    assert.equal(state.photo,'家庭 NAS');
    assert.equal(state.removed,false);
    disk('start');disk('interrupt');
    storagePreview='a';
    assert.match(storagePage(),/传输中断/);
    disk('toggle-nas');disk('move');
    assert.match(sheet.innerHTML,/续传/);
    disk('retry');disk('bad');disk('remove-ok');
    assert.equal(state.removed,false);
    assert.ok(diskFindings(state).some(r=>r[2].includes('校验失败')));
    disk('retry');disk('pass');
    assert.equal(state.removed,false);
    disk('toggle-nas');disk('remove-ok');
    assert.equal(state.removed,false);
    disk('toggle-nas');
    disk('remove');disk('remove-ok');
    assert.equal(state.removed,true);
    disk('toggle-nas');
    assert.equal(diskRecovery(state).count,4);
    disk('toggle-nas');disk('spare-ok');disk('toggle-nas');
    assert.equal(diskRecovery(state).count,6);
    assert.equal(diskExport('all').length,5);
    assert.equal(diskExport('private').length,1);
    assert.equal(diskExport('shared').length,4);
    assert.equal(diskExport('unknown').length,0);
    const entry=S.logs.find(r=>r.id===1);
    entry.share=false;
    S.user='yuan';
    assert.equal(diskRecovery(S.disk.yuan).shared,3);
    disk('policy-ok','he');
    assert.equal(S.disk.yuan.photo,'个人云');
    assert.equal(S.disk.yuan.photosSafe,false);
    assert.equal(diskRecovery(S.disk.yuan).count,3);
    assert.doesNotMatch(JSON.stringify(diskExport('all')),/风筝|留一个下午|书包/);
    S.logs.find(r=>r.id===6).deleted=true;
    assert.equal(diskExport('private').length,0);
  `).runInNewContext(scope);
});

test('R1 features refer to planned versions and keep estimates separate from the baseline', async () => {
  const scope = await source('docs/interaction-scope.md');
  const review = await source('docs/interaction-review.md');
  const groups = (await dataFor('versions')).flatMap(stage => stage.branches);
  const versions = new Set(groups.flatMap(g => [g.id, ...g.rows.map(r => r.tag)]));
  const names = new Set();
  for (const [, name, refs] of scope.matchAll(/^\| (?:个人|家庭|助手|时光|数据) \| (.+?) \| (.+?) \|/gm)) {
    names.add(name);
    assert.ok(review.includes('| ' + name + ' |'), name);
    for (const ref of refs.split('、')) assert.ok(versions.has(ref), ref);
  }
  assert.equal(names.size, 29);
  const {batches, reviewWeeks, weeklyDays} = JSON.parse(await source('docs/batches.json'));
  const estimates = new Map([...scope.matchAll(/^\| (M\d+) \| (\d+) \| (\d+)–(\d+) \|/gm)]
    .map(([, id, base, low, high]) => [id, [+base, +low, +high]]));
  let weeks = [reviewWeeks, reviewWeeks, reviewWeeks];
  for (const {id, days} of batches.slice(1)) {
    const [base, low, high] = estimates.get(id) ?? [days, 0, 0];
    assert.equal(base, days, id);
    weeks = [0, low, high].map((extra, i) => weeks[i] + Math.ceil((days + extra) / weeklyDays));
    if (['M04','M07','M08','M16','X04'].includes(id)) {
      const line = scope.split('\n').find(line => line.startsWith('| ' + id + ' ·'));
      assert.ok(line?.endsWith(`| ${weeks[0]} | ${weeks[1]}–${weeks[2]} |`), id);
    }
  }
});
