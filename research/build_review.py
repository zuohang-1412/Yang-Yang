"""Check the annotated M00 snapshot and build its offline reader. Python 3, no network."""
import argparse
import csv
import json
from collections import Counter
from pathlib import Path

from build_browser import load_records

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
OUT = ROOT / 'docs/competitor-review.html'
RESULTS = {'已完整吸收', '已部分吸收', '可以融合优化', '值得新增', '明确舍弃', '资料不足待核实', '重复能力合并'}


def require(ok, where):
    if not ok:
        raise ValueError('需要复核 ' + where)


def read_table(name, headers):
    with (HERE / name).open(encoding='utf-8', newline='') as stream:
        reader = csv.reader(stream, delimiter='\t')
        header = next(reader)
        require(header == headers.split(), name + ' 表头')
        rows = {}
        for row in reader:
            key = f'{name} 第 {reader.line_num} 行'
            require(len(row) == len(header) and all(row) and row[0] not in rows, key)
            rows[row[0]] = row
        return rows


def read_review():
    leads = read_table('lead-review.tsv', '线索号 文件 类别 竞品 资料 描述数 原关联版本 借鉴场景判断 场景对照版本 复审建议')
    rows = read_table('feature-review.tsv', '条目号 线索号 竞品 功能原文 资料 复审结果 主项判断 归并到 对照版本 对照能力 提案 依据或建议')
    plans = read_table('review-proposals.tsv', '提案 建议顺序 提议补项 对照版本 建议验收条件 本轮处理 验收版本 执行说明')
    roadmap = {}
    for line in (ROOT / 'ROADMAP.md').read_text(encoding='utf-8').splitlines():
        if line.startswith('| v'):
            # 复审数据使用稳定的功能编号，交付版本单列。
            _release, tag, title, check = [part.strip() for part in line.strip('|').split('|')]
            require(tag not in roadmap, tag)
            roadmap[tag] = [title, check]
    # M00 复审只覆盖原 374 项，后续负责人新增的两组需求另行验收。
    additions = {f'v2.{group}.{i}' for group in (13, 14) for i in range(4)}
    require(additions <= roadmap.keys(), '宠物与密码管理排期')
    roadmap = {tag: row for tag, row in roadmap.items() if tag not in additions}
    require(len(roadmap) == 374, 'M00 复审基线')

    prd = (ROOT / 'docs/PRD.md').read_text(encoding='utf-8').splitlines()
    require(set(plans) == {f'R{i:02}' for i in range(1, 23)}, '复审编号')
    for key, (_, priority, title, refs, check, status, versions, note) in plans.items():
        later = priority == '后评'
        expected = '保留后评' if later else ('已确认 A' if key == 'R01' else '按推荐纳入')
        require(status == expected and (versions == '—') == later, key + ' 处理状态')
        tags = set() if later else set(versions.split())
        marked = {tag for tag, (_, rule) in roadmap.items() if '【' + key + '】' in rule}
        require(tags == marked and tags <= set(refs.split()), key + ' 验收版本')
        entries = [line for line in prd if line.startswith(f'| {key} {title} |')]
        suffix = f"| {versions.replace(' ', '、')} | {note if later else check} |"
        require(len(entries) == 1 and entries[0].endswith(suffix), key + ' PRD 补充')

    originals = {r['name']: r for r in load_records()}
    require(len(originals) == len(leads) == 121 and len(rows) == 3070, '本轮样本数量')
    seen = set()
    used = set()
    details = {}
    for path in sorted(HERE.glob('*.json')):
        for i, source in enumerate(json.loads(path.read_text(encoding='utf-8')), 1):
            lead = f'{path.stem.upper()}-{i:02}'
            original = originals.pop(source['name'])
            evidence = original['status']
            name = original['name']
            line = leads[lead]
            require(line[1:7] == [path.name, original['group'], name, evidence,
                    str(len(source['features'])), ' '.join(original['targets']) or '—'], lead)
            require(line[7] in {'补查场景', '复用已有验收', '资料待核', '外部导入暂缓'}, lead)
            require((evidence != '公开资料') == (line[7] == '资料待核'), lead)
            require((line[8] == '—' and not source['features']) or set(line[8].split()) <= roadmap.keys(), lead)
            details[lead] = [line, original['idea'], original['note'], original['sources']]
            for j, text in enumerate(source['features'], 1):
                key = f'{lead}-{j:03}'
                row = rows[key]
                require(row[1:5] == [lead, name, text, evidence], key + ' 原文或来源')
                result, base, parent, tags, title, proposal, reason = row[5:]
                require(result in RESULTS and base in RESULTS - {'重复能力合并'}, key)
                require((evidence != '公开资料') == (result == '资料不足待核实'), key)
                if result == '重复能力合并':
                    require(parent in seen and rows[parent][5] == base and rows[parent][8:11] == row[8:11], key)
                else:
                    require(parent == '—' and result == base, key)
                if base in ('明确舍弃', '资料不足待核实'):
                    require(tags == title == proposal == '—', key)
                else:
                    require(set(tags.split()) <= roadmap.keys(), key + ' 对照版本')
                    if base == '值得新增':
                        require(plans[proposal][2:5] == [title, tags, reason], key + ' 提案')
                        used.add(proposal)
                    else:
                        require(proposal == '—' and roadmap[tags][0] == title, key + ' 版本名称')
                        if base == '已完整吸收':
                            require(reason == '验收依据 · ' + roadmap[tags][1], key + ' 验收条件变化')
                seen.add(key)
    require(not originals and seen == rows.keys() and used == plans.keys(), '遗漏或多余项')
    counts = Counter(r[5] for r in rows.values())
    print(f'{len(leads)} 条线索，{len(rows)} 条描述，{len(used)} 组提案', dict(counts))
    return dict(leads=details, features=list(rows.values()), proposals=list(plans.values()), roadmap=roadmap)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='只校验，不写文件')
    args = parser.parse_args()
    data = json.dumps(read_review(), ensure_ascii=False, separators=(',', ':')).replace('<', r'\u003c')
    page = PAGE.replace('$$DATA$$', data)
    if args.check:
        require(OUT.read_text(encoding='utf-8') == page, '离线页未更新')
    else:
        OUT.write_text(page, encoding='utf-8')


PAGE = r"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>秧秧 · 竞品复审</title>
<style>
*{box-sizing:border-box}
body{background:#f8f8f2;color:#233e34;font:16px/1.6 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif;margin:0}
main{width:min(1080px,93%);margin:0 auto 55px}
a,button{color:#246347}a{text-underline-offset:4px}
header,.bar,.filters,nav,.entry,.links{display:flex;gap:10px;flex-wrap:wrap;align-items:center}
header,.bar{justify-content:space-between}header{padding:20px 0;border-bottom:1px solid #d2dece}
header b{font:700 22px "Songti SC",serif;letter-spacing:2px}
h1{font:700 clamp(26px,4vw,39px)/1.3 "Songti SC",serif;margin:26px 0 9px}
p{margin:7px 0}small,.muted{font-size:14px;color:#566a60}
nav{margin:22px 0 12px}
input,button,select{font:inherit;padding:9px 13px;border-radius:9px;border:1px solid #c5d5c4;background:#fffefb;min-width:0;max-width:100%}
button,summary,select{cursor:pointer}input{flex:1 1 260px}select,input{color:inherit}
button[aria-pressed=true]{background:#225e43;color:#fff;border-color:#225e43}
button:hover,summary:hover{background:#edf4e8;color:#234d3a}
button:disabled{cursor:default;opacity:.45}
:focus-visible{outline:3px solid #be733d;outline-offset:2px}
.filters{padding:12px;border-radius:13px;background:#e6eee3}
.bar{padding:12px 1px}.bar button,.links button{padding:5px 11px;font-size:14px}
details{background:#fffefb;border:1px solid #dae3d4;border-radius:12px;margin-bottom:9px;overflow-wrap:anywhere}
summary{padding:15px 19px;list-style:none;border-radius:12px}
summary::-webkit-details-marker{display:none}
.entry strong{flex:1 1 280px;font-size:17px;line-height:1.45}
.entry:after{content:'＋';font-weight:bold}details[open] .entry:after{content:'−'}
mark{border-radius:6px;font-size:14px;padding:2px 8px;background:#e7efe4;color:#225c40}
mark.warm{background:#f8ead9;color:#8e491b}
.sub{padding-top:5px;color:#576e60;font-size:14px}
.body{margin:0 19px;padding:11px 0 17px;border-top:1px solid #dce4da}
blockquote{margin:10px 0 14px;padding:10px 15px;border-left:3px solid #9aaa89;background:#f4f6ed}
.links{margin-top:12px;font-size:14px}footer{padding:20px 0}
[hidden]{display:none!important}
@media(max-width:640px){nav{gap:5px}nav button{font-size:14px;padding:8px;flex:auto}select{flex:auto}.entry{gap:6px}.entry strong{flex-basis:100%;order:4}mark{margin-right:auto}summary{padding:12px}.body{margin:0 12px}header{font-size:14px}.bar{font-size:14px}}
</style>
</head>
<body>
<main>
<header><b>秧秧　/　M00</b><a href="competitors.html">查看原始调研与来源 ↗</a></header>
<h1>竞品功能复审</h1>
<p>对照 PRD 2.1 和 374 项路线图验收条件。展开一行可核对原文、取舍和关联版本。</p>
<p class="muted">资料截至 2026 年 12 月 16 日。原文保留复审时的设计判断。19 组已纳入验收条件，3 组保留后评。应用验收见项目进度。</p>
<nav id="tabs" aria-label="复审视图"></nav>
<div class="filters">
<input id="q" type="search" aria-label="搜索" placeholder="搜索竞品、原文、版本或编号">
<select id="group" aria-label="类别"></select>
<select id="status" aria-label="复审结果"></select>
<button id="clear">清空</button>
</div>
<div class="bar"><span id="count" role="status"></span><div><button id="prev">上一页</button> <button id="next">下一页</button></div></div>
<section id="list" aria-label="复审条目"></section>
<footer class="muted">每条描述只计一次。合并项可追溯到主项。明确舍弃指本轮不按原方式采用，包含暂缓项。候选应用与截图描述单列待核，美芽仅保留名称。</footer>
</main>
<script type="application/json" id="data">$$DATA$$</script>
<script>
'use strict';
const $ = id => document.getElementById(id);
const {leads,features,proposals,roadmap} = JSON.parse($('data').textContent);
const byProposal = Object.fromEntries(proposals.map(p => [p[0],features.filter(f=>f[10]===p[0])]));
const modes = [proposals,features,Object.values(leads).map(e=>e[0])];
const labels = ['处理结果','功能原文','竞品线索'];
const esc = s => String(s).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
const jump = (mode,q,title) => '<button data-mode="'+mode+'" data-q="'+esc(q)+'">'+esc(title)+'</button>';
function checks(tags) {
  if(tags==='—')return '';
  return tags.split(' ').map(t=>'<blockquote><b>'+esc(t+'　'+roadmap[t][0])+'</b><br>'+esc(roadmap[t][1])+'</blockquote>').join('');
}
function source(id){
  const [r,idea,note,urls] = leads[id];
  return '<p><b>'+esc(r[3])+'</b> · '+esc(r[4])+' · '+esc(r[1])+'</p><p class="muted">'+esc(note)+'</p><div class="links">'+
    urls.map((url,i)=>'<a href="'+esc(url)+'" target="_blank" rel="noopener noreferrer">来源 '+(i+1)+' ↗</a>').join('')+'</div>';
}
function item(r,mode){
  let status,title,ref,sub,body,group='';
  if(mode===0){
    const [id,priority,name,tags,rule,decision,versions,note]=r;
    const matches=byProposal[id];
    status=decision;title=name;ref=id+' · '+priority+' · '+matches.length+' 条原文';
    sub=rule;
    body='<p><b>'+esc(decision)+'</b>　'+esc(note)+'</p>'+
      (versions==='—'?'':'<p>验收版本　'+esc(versions)+'</p>')+
      '<p><b>原始线索</b></p>'+matches.map(f=>'<p>'+jump(1,f[0],f[0])+' '+esc(f[2]+' · '+f[3])+'</p>').join('')+
      '<div class="links">'+jump(1,id,'查看全部关联描述')+'</div><p><b>对照版本与现有条件</b></p>'+checks(tags);
  } else if(mode===1){
    const [id,lid,brand,text,evidence,result,base,parent,tags,name,plan,why]=r;
    status=result;title=text;ref=id;group=leads[lid][0][2];
    sub=brand+' · '+evidence+(tags==='—'?'':' · '+(plan==='—'?tags:plan)+' '+name);
    body='<div class="links">'+jump(2,lid,'查看 '+brand+' 的借鉴场景')+
      (parent==='—'?'':jump(1,parent,'主项 '+parent+' · '+base))+(plan==='—'?'':jump(0,plan,'提案 '+plan))+'</div>'+
      (base==='已完整吸收'?'':'<p>'+esc(why)+'</p>')+checks(tags)+source(lid);
  } else {
    const [id,file,category,name,evidence,n,original,result,tags,action]=r;
    status=result;title=name;ref=id;group=category;
    sub=category+' · '+evidence+' · '+n+' 条描述　'+action;
    body='<p><b>原借鉴场景</b></p><p>'+esc(leads[id][1])+'</p><p class="muted">原关联版本　'+esc(original)+'</p>'+
      (n==='0'?'':'<div class="links">'+jump(1,id,'逐条查看 '+n+' 条描述')+'</div>')+checks(tags)+source(id);
  }
  const warm=['保留后评','值得新增','资料不足待核实','资料待核','补查场景'].includes(status);
  const head='<summary><div class="entry"><mark class="'+(warm?'warm':'')+'">'+esc(status)+'</mark><strong>'+esc(title)+'</strong><small>'+esc(ref)+'</small></div><div class="sub">'+esc(sub)+'</div></summary>';
  return {id:r[0].toLowerCase(),status,group,head,body,terms:[...r,sub,group,...(mode===0?byProposal[r[0]].flatMap(f=>f.slice(0,4)):[])].join(' ').toLowerCase()};
}
const pages=modes.map((rows,m)=>rows.map(r=>item(r,m)));
let mode=0,page=0,filtered=[];
const size=25;
function options(node,all,values){
  const counts = new Map();
  for(const v of values)counts.set(v,1+(counts.get(v)||0));
  node.replaceChildren(new Option(all,''));
  for(const [v,n] of counts)node.add(new Option(v+' · '+n,v));
}
function render(reset=true){
  if(reset)page=0;
  const words=$('q').value.trim().toLowerCase().split(/\s+/);
  const exact=words.length===1&&pages[mode].some(r=>r.id===words[0]);
  filtered=pages[mode].filter(r=>(!exact||r.id===words[0])&&(!$('status').value||$('status').value===r.status)&&
    (!$('group').value||$('group').value===r.group)&&words.every(w=>r.terms.includes(w)));
  const start=page*size,total=filtered.length;
  $('list').innerHTML=filtered.slice(start,start+size).map(r=>'<details>'+r.head+'<div class="body">'+r.body+'</div></details>').join('');
  $('count').textContent=total?(start+1)+'–'+Math.min(start+size,total)+' / '+total+' 条':'没有匹配项，可清空筛选';
  $('prev').disabled=page===0;
  $('next').disabled=start+size>=total;
}
function switchTo(m,q=''){
  mode=m;
  $('q').value=q;
  $('tabs').innerHTML=labels.map((t,i)=>'<button data-mode="'+i+'" aria-pressed="'+(m===i)+'">'+t+' '+modes[i].length.toLocaleString('en-US')+'</button>').join('');
  $('group').hidden=m===0;
  options($('group'),'全部类别',m===0?[]:pages[m].map(r=>r.group));
  options($('status'),m===0?'全部处理状态':'全部结果',pages[m].map(r=>r.status));
  render();
  if(q && filtered.length===1)$('list').firstElementChild.open=true;
}
document.addEventListener('click',event=>{
  const b=event.target.closest('button[data-mode]');
  if(!b)return;
  switchTo(Number(b.dataset.mode),b.dataset.q||'');
  if(b.dataset.q)$('tabs').scrollIntoView();
});
$('q').oninput=$('status').onchange=$('group').onchange=()=>render();
$('clear').onclick=()=>switchTo(mode);
$('prev').onclick=()=>{page--;render(false);$('tabs').scrollIntoView()};
$('next').onclick=()=>{page++;render(false);$('tabs').scrollIntoView()};
switchTo(0);
</script>
</body>
</html>
"""

if __name__ == '__main__':
    main()
