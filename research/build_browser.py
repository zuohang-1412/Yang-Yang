"""Rebuild the self-contained comparison browser with Python 3, without a network."""
import json
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "docs" / "competitors.html"
AS_OF = "2026-12-16"


def load_records():
    records = []
    for path in sorted((ROOT / "research").glob("*.json")):
        rows = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(rows, list):
            raise ValueError(f"{path.name} 应为数组")
        for item in rows:
            for key in ("name", "group", "strength", "gap", "idea", "note"):
                if not isinstance(item[key], str) or not item[key].strip():
                    raise ValueError(f"{path.name} 缺少有效的 {key}")
            for key in ("features", "sources"):
                if not isinstance(item[key], list) or not all(isinstance(v, str) and v for v in item[key]):
                    raise ValueError(f"{path.name} 中的 {key} 应为字符串数组")
            for link in item["sources"]:
                url = urlsplit(link)
                if not url.hostname or url.scheme not in ("http", "https") or any(c.isspace() for c in link):
                    raise ValueError(f"{path.name} 含无效来源地址")
            # Identity uncertainty can live in notes, even when the product name looks certain.
            if not item["sources"]:
                status = "仅截图" if "截图" in item["note"] else "仅名称"
            elif "候选" in item["name"] + item["note"] or "名称待核" in item["name"]:
                status = "候选应用"
            else:
                status = "公开资料"
            records.append(dict(item, status=status, file=path.name))
    # Each research lead maps to proposed product capabilities. Validate against the source roadmap.
    coverage = dict(line.split("\t") for line in (ROOT / "research/coverage.tsv").read_text(encoding="utf-8").splitlines())
    labels = {line.split("|")[2].strip(): line.split("|")[3].strip()
              for line in (ROOT / "ROADMAP.md").read_text(encoding="utf-8").splitlines() if line.startswith("| v")}
    for r in records:
        tags = coverage.pop(r["name"])
        r["targets"] = {tag: labels[tag] for tag in tags.split()} if tags != "待核" else {}
        if bool(r["features"]) != bool(r["targets"]):
            raise ValueError("有功能资料的产品需要版本映射 " + r["name"])
    if coverage:
        raise ValueError("多余的产品映射 " + str(coverage))
    # Follow the family's journey in the first categories, and list uncertain matches last.
    first = {"情侣互动": 0, "家庭协作": 1, "成长相册": 2, "未来书信": 3}
    groups = dict.fromkeys(r["group"] for r in records)
    order = {k: n for n, k in enumerate(sorted(groups, key=lambda k: first.get(k, 4)))}
    return sorted(records, key=lambda r: (order[r["group"]], r["status"] != "公开资料"))


PAGE = r"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light">
<meta name="referrer" content="no-referrer">
<title>秧秧 · 家庭应用调研</title>
<style>
:root{--ink:#253f31;--leaf:#246344;--soft:#e8f1e5;--paper:#f8f8f1;--white:#fffef9;--line:#dce3d7;--fade:#586c5d;--ochre:#974725;--serif:"Songti SC","Noto Serif CJK SC",STSong,serif}
*{box-sizing:border-box}
[hidden]{display:none!important}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.62 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif}
button,select,input{font:inherit;color:inherit}button,select,input[type=checkbox]{cursor:pointer}
button{border:none;background:transparent;padding:0}button:disabled{cursor:default}
button:focus-visible,input:focus-visible,select:focus-visible,a:focus-visible,[tabindex="0"]:focus-visible{outline:3px solid #c37232;outline-offset:-2px}
a{color:var(--leaf);text-underline-offset:4px}a:hover{text-decoration-thickness:2px}
h1,h2,h3,p,ol{margin:0}svg{flex:none;display:block}small,.sub{font-size:14px;color:var(--fade)}
.wrap{width:min(1340px,94%);margin:auto}
header,.brand,.row,.summary,.searchbox,.name,.heading,.tray,.split,.counts,.cardHead{display:flex;align-items:center;gap:12px}
header,.summary,.split,.cardHead{justify-content:space-between}
header{min-height:70px;border-bottom:1px solid var(--line)}
.brand b{font:700 25px var(--serif);letter-spacing:2px}
.brand span{font-size:15px;letter-spacing:2px;padding-left:15px;border-left:1px solid #c3cfc0}
time,.num,.qty,.counts b{font-variant-numeric:tabular-nums}
.summary{padding:25px 0 22px;align-items:flex-end}
h1{font:700 clamp(28px,3vw,37px)/1.35 var(--serif);letter-spacing:1px}
.summary .sub{margin-top:6px}
.counts{gap:22px;flex:none}
.counts span{display:grid;color:var(--fade);font-size:13px;min-width:67px}
.counts span+span{padding-left:20px;border-left:1px solid #cbd6c9}
.counts b{font:600 28px/1.15 Georgia,serif;color:var(--leaf)}
.toolbar{background:#edf2e8;padding:13px;border:1px solid #d8e2d2;border-radius:15px;display:grid;grid-template-columns:minmax(200px,1fr) auto auto auto;gap:10px;align-items:center}
.searchbox,select,.outline{background:var(--white);border:1px solid #cbd8c7;border-radius:9px;min-height:45px}
.searchbox{padding:0 12px;gap:8px;min-width:0}.searchbox input{width:100%;min-width:0;background:transparent;border:0;min-height:41px;padding:5px 2px}
.searchbox:focus-within{outline:2px solid var(--leaf)}.searchbox input:focus{outline:none}
select,.outline{padding:7px 12px;font-size:15px;max-width:100%}
.text{font-size:14px;padding:7px;color:var(--leaf);font-weight:600;min-height:40px}
.text:hover,.link:hover{text-decoration:underline;text-underline-offset:4px}
.actions{display:flex;gap:12px;align-items:center}
.primary{padding:10px 18px;background:var(--leaf);color:white;font-weight:600;border-radius:10px;font-size:15px;white-space:nowrap;min-height:45px}
.primary:disabled{color:#536858;background:#dce6d8}
.primary:not(:disabled):hover{background:#174e34}
.outline:hover{background:var(--soft)}
.tray{margin:10px 0 0;flex-wrap:wrap;gap:8px}
.chip{background:#fffef8;border:1px solid #cedac8;border-radius:20px;font-size:14px;padding:6px 11px;overflow-wrap:anywhere}
.chip:hover{background:#f9e9dc}
#browse{display:grid;grid-template-columns:minmax(290px,28%) minmax(0,1fr);gap:22px;align-items:start;margin:20px 0}
.panel{background:var(--white);border:1px solid var(--line);border-radius:16px}
aside{position:sticky;top:14px;overflow:hidden}
aside .split{padding:15px 17px 10px}
#count{font-size:14px;color:var(--fade);font-variant-numeric:tabular-nums}
.hint{font-size:13px;color:var(--fade);padding:0 17px 12px;border-bottom:1px solid var(--line)}
#results{max-height:clamp(340px,calc(100dvh - 338px),760px);overflow:auto;scrollbar-color:#bdcdb9 transparent}
.product{display:flex;align-items:center;text-align:left;gap:0;border-bottom:1px solid #e8eadf;padding:0 5px}
.product:last-child{border-bottom:0}.product:hover{background:#f3f6ed}
.product.active{background:#e5efe2;box-shadow:inset 4px 0 var(--leaf)}
.product label{display:grid;place-items:center;align-self:stretch;padding:0 11px;cursor:pointer}
.pick{width:19px;height:19px;margin:0;accent-color:var(--leaf)}
.name{padding:12px 10px 12px 0;text-align:left;justify-content:space-between;flex:1;min-width:0;gap:8px}
.name strong{display:block;line-height:1.45;font-size:16px;overflow-wrap:anywhere}
.name small{display:block;margin-top:4px;font-size:13px}
.qty{font-size:13px;color:var(--fade);white-space:nowrap}
.warn{color:var(--ochre)}.badge{font-size:13px;padding:3px 8px;background:var(--soft);border-radius:5px;color:var(--leaf);white-space:nowrap}
.badge.warn{background:#fbead6;color:var(--ochre)}
#detail{padding:24px 27px;scroll-margin-top:12px;min-width:0}
.cardHead{align-items:flex-start;flex-wrap:wrap;gap:10px}
.heading{flex-wrap:wrap;gap:8px}
h2{font:700 28px/1.4 var(--serif);overflow-wrap:anywhere;margin:7px 0 0}
h3{font-size:16px;color:var(--leaf);margin-bottom:5px}
.insights{display:grid;grid-template-columns:1fr 1fr;margin-top:19px;gap:18px}
.insights>div:nth-child(2) h3{color:var(--ochre)}
.insights p{line-height:1.75}
.idea{grid-column:1/-1;padding:15px 18px;background:#edf4e9;border-left:3px solid #61936b;border-radius:0 10px 10px 0}
.block{margin-top:23px;border-top:1px solid var(--line);padding-top:19px}
.block .split{flex-wrap:wrap;gap:8px;margin-bottom:8px}
.block h3{margin:0;font-size:18px;color:var(--ink)}
.features{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:0 25px;padding:0;list-style:none}
.feature{display:flex;align-items:baseline;gap:9px;padding:9px 0;border-bottom:1px dashed #e1e6d9;overflow-wrap:anywhere}
.num{font:13px/1.5 ui-monospace,monospace;color:#708370}
.feature.hit{font-weight:600;color:#184e32}.feature.hit .num{color:var(--ochre)}
mark{background:#fde2ae;color:#543615;border-radius:3px}
.note{font-size:15px;line-height:1.75;color:var(--fade);margin:9px 0;overflow-wrap:anywhere}
.sources{display:flex;gap:8px 14px;flex-wrap:wrap;overflow-wrap:anywhere;font-size:14px}
.empty{text-align:center;color:var(--fade);padding:34px 14px}
#comparison{padding:17px 0}
#comparison .split{flex-wrap:wrap;margin-bottom:12px}
.scroller{overflow:auto;max-height:75dvh;scrollbar-color:#9eb59a #f2f4ed}
table{border-collapse:separate;border-spacing:0;table-layout:fixed;width:100%;min-width:calc(var(--columns) * 314px)}
th,td{border-right:1px solid var(--line);border-bottom:1px solid var(--line);text-align:left;padding:16px 20px;vertical-align:top;overflow-wrap:anywhere}
th:last-child,td:last-child{border-right:0}
thead th{position:sticky;top:0;z-index:1;background:#e5efe2;padding-top:13px;padding-bottom:13px}
thead strong{display:block;font:700 21px/1.4 var(--serif);margin-bottom:4px}
td .features{grid-template-columns:minmax(0,1fr);font-size:15px}
td .note{margin-top:0}
tr.proposal{background:#f2f6ec}
footer{padding:15px 0 24px;border-top:1px solid var(--line);font-size:13px;color:var(--fade)}
@media(min-width:1150px){.features{grid-template-columns:repeat(3,minmax(0,1fr))}}
@media(max-width:950px){.counts{gap:12px}.counts span+span{padding-left:12px}.summary{flex-wrap:wrap}.toolbar{grid-template-columns:1fr 1fr auto}.searchbox{grid-column:1/-1}#browse{grid-template-columns:260px minmax(0,1fr);gap:12px}#detail{padding:18px}.insights{grid-template-columns:1fr}.features{grid-template-columns:minmax(0,1fr)}}
@media(max-width:730px){
.wrap{width:calc(100% - 26px)}header{min-height:57px}.brand{gap:6px}.brand b{font-size:22px}.brand span{padding-left:8px;font-size:13px;letter-spacing:0}header .sub{font-size:12px}
.summary{padding:16px 0;gap:13px}.summary .sub{font-size:13px}.counts{gap:19px}.counts span{font-size:12px;min-width:0}.counts b{font-size:23px}
.toolbar{grid-template-columns:repeat(2,minmax(0,1fr));padding:8px;gap:7px}.actions{grid-column:1/-1;justify-content:space-between}select{padding:6px;font-size:14px}
#browse{display:block;margin:12px 0}aside{position:static;margin-bottom:12px}#results{max-height:225px}.name{padding:9px 8px 9px 0}#detail{padding:16px}
h2{font-size:24px}.insights{gap:14px}.cardHead .outline{font-size:14px;min-height:40px}
.scroller{max-height:72dvh}table{min-width:calc(var(--columns) * max(144px, 46vw))}td,th{padding:10px;font-size:15px}thead strong{font-size:18px}td .feature{gap:5px}.hint{padding-bottom:8px}aside .split{padding:10px 16px 5px}
}
.pages{display:flex;gap:18px;font-size:14px;align-items:center}
.pages a{color:var(--leaf);text-underline-offset:4px}
@media(max-width:730px){.pages{gap:12px;font-size:13px}.brand span,.pages .sub{display:none}}
</style>
</head>
<body>
<div class="wrap">
<header>
 <div class="brand">
  <svg width="40" height="40" viewBox="0 0 40 40" aria-hidden="true"><path d="M20 34Q20 22 24 16" fill="none" stroke="#326b48" stroke-width="3" stroke-linecap="round"/><path d="M21 21C19 9 26 4 36 4Q37 20 21 21" fill="#327453"/><path d="M19 26Q3 25 3 10Q19 10 19 26" fill="#84a66a"/><circle cx="9" cy="32" r="3" fill="#da7848"/></svg>
  <b>秧秧</b><span>一屋小事</span>
 </div>
 <nav class="pages"><span class="sub">资料截至 <time>__DATE__</time></span><a href="versions.html">版本路线图</a><a href="journey.html">家庭演示</a></nav>
</header>
<main>
 <div class="summary">
  <div><h1>家庭应用调研</h1><p class="sub">根据公开资料与截图整理，未经实测。功能按条目计数，同类能力会重复出现。</p></div>
  <div class="counts" id="totals"></div>
 </div>
 <section aria-label="调研操作">
  <div class="toolbar">
   <label class="searchbox">
    <svg width="20" height="20" viewBox="0 0 24 24" stroke="#547060" stroke-width="2" fill="none" aria-hidden="true"><circle cx="10" cy="10" r="7"/><path d="m15 15 7 7"/></svg>
    <input id="search" type="search" placeholder="搜产品、功能或计划版本" aria-label="搜索名称、分组或功能" autocomplete="off">
   </label>
   <select id="group" aria-label="应用分组"><option value="">全部分组</option></select>
   <select id="status" aria-label="资料范围"><option value="">全部资料</option></select>
   <div class="actions"><button id="reset" class="text">重置筛选</button><button class="primary" id="compare" disabled>并排比较（0）</button></div>
  </div>
  <div class="tray" id="tray" hidden><div id="selected" class="tray" style="margin:0"></div><button class="text" id="clear">清空已选</button></div>
 </section>
 <section id="browse" aria-label="浏览应用">
  <aside class="panel">
   <div class="split"><strong>应用目录</strong><span id="count" aria-live="polite"></span></div>
   <p class="hint">点名称查看详情，勾选两项以上可比较。</p>
   <div id="results"></div>
  </aside>
  <article id="detail" class="panel" tabindex="-1" aria-label="产品详情"></article>
 </section>
 <section id="comparison" hidden aria-label="并排比较">
  <div class="split"><button id="back" class="outline">← 返回目录</button><small>内容超出屏幕时可横向滑动。点已选名称移出比较。</small></div>
  <div class="panel scroller" tabindex="0" role="region" aria-label="产品对照表"><table id="matrix"></table></div>
 </section>
</main>
<footer>仅在本页内筛选和比较，刷新后清空选择。浏览无需联网，打开外部来源时需要网络。候选应用的功能仅对应所列候选版本，缺少资料不代表产品不支持。</footer>
<noscript>请在浏览器中启用 JavaScript 以查看内嵌的调研数据。</noscript>
</div>
<script id="data" type="application/json">__DATA__</script>
<script>
'use strict';
const $ = id => document.getElementById(id);
const data = JSON.parse($('data').textContent);
const esc = s => String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const lower = s => s.normalize('NFKC').toLowerCase();
const selected = new Set();
const byGroup = new Map(), byStatus = new Map();
let current = 0, terms = [], matches = [], comparing = false;
const add = (map,key) => map.set(key,(map.get(key)||0)+1);
data.forEach((r,id)=>{
 r.id=id;
 r.keys=lower([r.name,r.group,...r.features,...Object.keys(r.targets),...Object.values(r.targets)].join(' '));
 add(byGroup,r.group);
 add(byStatus,r.status);
});
for(const [id,map] of [['group',byGroup],['status',byStatus]]){
 for(const [key,n] of map) $(id).add(new Option(key+'（'+n+'）',key));
}
$('totals').innerHTML=[[data.length,'产品线索'],[byGroup.size,'应用分组'],[data.reduce((n,r)=>n+r.features.length,0),'功能条目']]
 .map(([n,k])=>'<span><b>'+n.toLocaleString('en-US')+'</b>'+k+'</span>').join('');

function highlighted(s){
 if(!terms.length) return esc(s);
 const words=terms.map(t=>t.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')).join('|');
 return s.split(new RegExp('('+words+')','ig')).map((s,i)=>i%2?'<mark>'+esc(s)+'</mark>':esc(s)).join('');
}
function badge(r){
 return '<span class="badge'+(r.status==='公开资料'?'':' warn')+'">'+r.status+'</span>';
}
function sources(r){
 const links=r.sources.map((href,i)=>{
  const host=new URL(href).hostname.replace(/^www\./,'');
  const title=({'apps.apple.com':'App Store','play.google.com':'Google Play','app.mi.com':'小米应用商店','sj.qq.com':'应用宝'})[host]||host;
  return '<a href="'+esc(href)+'" target="_blank" rel="noopener noreferrer" title="'+esc(href)+'">'+(i+1)+' · '+esc(title)+' ↗</a>';
 });
 return '<p class="note">'+esc(r.note)+'</p><div class="sources">'+(links.join('')||'<span class="warn">暂无可核对的公开来源 · '+r.status+'</span>')+'</div>';
}
function features(r){
 if(!r.features.length) return '<p class="note">产品身份待确认，暂无可核对的功能条目。</p>';
 const rows=r.features.map((s,i)=>({s,i,hit:terms.some(t=>lower(s).includes(t))}));
 rows.sort((a,b)=>Number(b.hit)-Number(a.hit));
 return '<ol class="features">'+rows.map(({s,i,hit})=>'<li class="feature'+(hit?' hit':'')+'"><span class="num">'+String(i+1).padStart(2,'0')+'</span><span>'+highlighted(s)+'</span></li>').join('')+'</ol>';
}
const fields=[['strength','长处'],['gap','局限与风险'],['idea','秧秧可以怎么做']];
function section(r,key,title){
 return '<div class="'+key+'"><h3>'+title+'</h3><p>'+esc(r[key])+'</p></div>';
}
function targets(r){
 return '<div class="block"><h3>纳入秧秧的计划</h3><div class="sources">'+(Object.entries(r.targets).map(([tag,label])=>'<a href="versions.html#'+tag+'">'+tag+' · '+esc(label)+' ↗</a>').join('')||'等待核对名称与功能资料')+'</div></div>';
}
function detail(){
 const r=data[current];
 if(!r){$('detail').innerHTML='<div class="empty">没有匹配的条目。请换个词，或重置筛选。</div>';return;}
 const hits=r.features.filter(s=>terms.some(t=>lower(s).includes(t))).length;
 $('detail').innerHTML='<div class="cardHead"><div><div class="heading">'+badge(r)+'<small>'+highlighted(r.group)+'</small></div><h2>'+highlighted(r.name)+'</h2></div>'+
  '<button class="outline" id="toggle" aria-pressed="'+selected.has(r.id)+'">'+(selected.has(r.id)?'移出比较':'＋ 加入比较')+'</button></div>'+
  '<div class="insights">'+fields.map(([key,title])=>section(r,key,title)).join('')+'</div>'+
  targets(r)+'<div class="block"><div class="split"><h3>资料与来源</h3><small>'+esc(r.file)+'</small></div>'+sources(r)+'</div>'+
  '<div class="block"><div class="split"><h3>全部功能 · '+r.features.length+' 条</h3><small>'+(hits?'匹配 '+hits+' 条，已优先显示，保留原序号':'')+'</small></div>'+features(r)+'</div>';
 $('toggle').onclick=()=>{choose(r.id);$('toggle').focus({preventScroll:true});};
}
function renderList(){
 const count=matches.length;
 $('count').textContent=count+' / '+data.length+' 条';
 $('results').innerHTML=matches.map(r=>'<div class="product'+(current===r.id?' active':'')+'" data-id="'+r.id+'">'+
  '<label><input type="checkbox" class="pick" aria-label="选择比较 '+esc(r.name)+'" '+(selected.has(r.id)?'checked':'')+'></label>'+
  '<button class="name" aria-current="'+(current===r.id)+'"><span><strong>'+highlighted(r.name)+'</strong><small>'+highlighted(r.group)+
  (r.status==='公开资料'?'':' · <span class="warn">'+r.status+'</span>')+'</small></span><span class="qty">'+r.features.length+' 条</span></button></div>').join('')||'<p class="empty">无匹配结果</p>';
}
function filter(){
 if(comparing) mode(false);
 terms=lower($('search').value.trim()).split(/\s+/).filter(Boolean);
 matches=data.filter(r=>(!$('group').value||r.group===$('group').value)&&(!$('status').value||r.status===$('status').value)&&terms.every(t=>r.keys.includes(t)));
 current=matches[0]?.id??-1;
 renderList();$('results').scrollTop=0;detail();
}
function selection(){
 const n=selected.size;
 $('compare').textContent='并排比较（'+n+'）';
 $('compare').disabled=n<2||comparing;
 $('tray').hidden=!n;
 $('selected').innerHTML=Array.from(selected,id=>'<button class="chip" data-id="'+id+'" aria-label="移出 '+esc(data[id].name)+'">'+esc(data[id].name)+' ×</button>').join('');
 document.querySelectorAll('.product .pick').forEach(el=>{el.checked=selected.has(Number(el.closest('.product').dataset.id));});
 if(comparing&&n<2) mode(false);
 else if(comparing) matrix();
 detail();
}
function choose(id){
 if(selected.has(id)) selected.delete(id);else selected.add(id);
 selection();
}
function matrix(){
 const rows=Array.from(selected,id=>data[id]);
 const head=rows.map(r=>'<th scope="col"><strong>'+esc(r.name)+'</strong>'+badge(r)+' <small>'+esc(r.group)+'</small></th>').join('');
 function line(title,html,cls=''){
  return '<tr class="'+cls+'">'+rows.map(r=>'<td><h3>'+title+'</h3>'+html(r)+'</td>').join('')+'</tr>';
 }
 $('matrix').style.setProperty('--columns',rows.length);
 $('matrix').innerHTML='<thead><tr>'+head+'</tr></thead><tbody>'+
  fields.map(([key,title])=>line(title,r=>esc(r[key]),key==='idea'?'proposal':'')).join('')+
  line('版本计划',targets)+line('资料与来源',sources)+line('功能条目',r=>'<small>共 '+r.features.length+' 条</small>'+features(r))+'</tbody>';
}
function mode(on){
 comparing=on;
 $('comparison').hidden=!on;$('browse').hidden=on;
 $('compare').disabled=on||selected.size<2;
 if(on){
  matrix();
  document.querySelector('.scroller').scrollTo(0,0);
 }else $('matrix').replaceChildren();
}
$('results').addEventListener('change',e=>{
 if(e.target.matches('.pick')) choose(Number(e.target.closest('.product').dataset.id));
});
$('results').addEventListener('click',e=>{
 const button=e.target.closest('.name');
 if(!button)return;
 current=Number(button.closest('.product').dataset.id);
 document.querySelectorAll('.product').forEach(row=>{
  const active=Number(row.dataset.id)===current;
  row.classList.toggle('active',active);row.querySelector('.name').setAttribute('aria-current',String(active));
 });
 detail();
 if(window.innerWidth<=730||$('detail').getBoundingClientRect().top<0)$('detail').scrollIntoView({block:'start'});
});
$('selected').onclick=e=>{const chip=e.target.closest('.chip');if(chip)choose(Number(chip.dataset.id));};
$('clear').onclick=()=>{selected.clear();selection();};
$('compare').onclick=()=>{mode(true);$('comparison').scrollIntoView({block:'start'});$('back').focus({preventScroll:true});};
$('back').onclick=()=>{mode(false);$('compare').focus();};
$('reset').onclick=()=>{for(const key of ['search','group','status'])$(key).value='';filter();$('search').focus();};
$('search').oninput=filter;
$('group').onchange=$('status').onchange=filter;
document.addEventListener('keydown',e=>{if(e.key==='Escape'&&comparing)$('back').click();});
filter();
</script>
</body>
</html>
"""


if __name__ == "__main__":
    rows = load_records()
    # Keep literal HTML tags in research text from terminating the embedded JSON element.
    data = json.dumps(rows, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    OUTPUT.write_text(PAGE.replace("__DATE__", AS_OF).replace("__DATA__", data), encoding="utf-8")
    print(f"{len(rows)} 条产品线索，{sum(len(r['features']) for r in rows)} 条功能 → {OUTPUT}")
