"""Generate docs/versions.html from all version rows in the repository roadmap."""
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "ROADMAP.md"
TARGET = ROOT / "docs" / "versions.html"


def roadmap(text):
    """Use the same major, feature and tag hierarchy as ROADMAP.md."""
    stages = []
    stage = branch = None
    seen = set()
    for number, line in enumerate(text.splitlines(), 1):
        if line.startswith(("## ", "### ")):
            heading = re.fullmatch(r"(#{2,3}) (v\d+(?:\.\d+)?) · (.+)", line)
            if not heading:
                if line.startswith(("## v", "### v")):
                    raise ValueError(f"第 {number} 行的版本标题格式有误")
                stage = branch = None
                continue
            level, code, name = heading.groups()
            if code in seen:
                raise ValueError(f"第 {number} 行的分组重复 {code}")
            seen.add(code)
            if level == "##":
                if code != f"v{len(stages)}":
                    raise ValueError(f"第 {number} 行的大版本顺序有误 {code}")
                stage = dict(id=code, name=name, goal="", branches=[])
                stages.append(stage)
                branch = None
            else:
                if not stage or code.rpartition(".")[0] != stage["id"]:
                    raise ValueError(f"第 {number} 行的小版本不属于当前阶段 {code}")
                branch = dict(id=code, name=name, rows=[])
                stage["branches"].append(branch)
        elif line.startswith("| v"):
            cells = [c.strip().replace(r"\|", "|") for c in re.split(r"(?<!\\)\|", line[1:].rstrip("|"))]
            if len(cells) != 3 or not all(cells) or not re.fullmatch(r"v\d+\.\d+\.\d+", cells[0]):
                raise ValueError(f"第 {number} 行需要版本号、唯一增量、通过条件三列")
            tag, change, check = cells
            if not branch or tag.rpartition(".")[0] != branch["id"] or tag in seen:
                raise ValueError(f"第 {number} 行的版本重复或不属于当前分组 {tag}")
            seen.add(tag)
            branch["rows"].append(dict(tag=tag, change=change, check=check))
        elif stage and not branch and line.strip() and not stage["goal"]:
            stage["goal"] = line.strip()
    if not stages or any(not s["goal"] or not s["branches"] or
                         any(not b["rows"] for b in s["branches"]) for s in stages):
        raise ValueError("每个大版本都需要目标、功能分组和具体的验收项")
    return stages


PAGE = r"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>秧秧 · 家庭成长路线图</title>
<style>
:root{--paper:#faf9f3;--white:#fffef9;--ink:#203d30;--muted:#5b7060;--leaf:#286847;--line:#dee4d8;--soft:#e6f0e2;--serif:"Songti SC","Noto Serif CJK SC",STSong,serif}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.65 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft Yahei",sans-serif}
main,header,footer{width:min(1180px,93%);margin:auto}
a,button,select,input{font:inherit;color:inherit}button,select{cursor:pointer}a{text-decoration:none}
button{background:none;border:0;padding:0}
button:hover:not(:disabled),nav a:hover{background:#edf3e9}
button:disabled{opacity:.45;cursor:default}
button:focus-visible,a:focus-visible,select:focus-visible,input:focus-visible{outline:3px solid #c27235;outline-offset:-2px}
svg{flex:none;display:block}h1,h2,h3,h4,p{margin:0}
.flex,header,.brand,nav,nav a,.tools,.search,.headline,.step,.stepper,.info,.stageTitle,.total,footer{display:flex;align-items:center;gap:10px}
header,.headline,.info,footer{justify-content:space-between}header{height:76px}
.brand b{font:700 25px var(--serif);letter-spacing:2px}.brand span{font-size:14px;letter-spacing:2px;padding-left:14px;margin-left:3px;border-left:1px solid #cdd8cb;color:var(--muted)}
nav{gap:9px}nav a{color:var(--leaf);font-size:14px;padding:8px 11px;border-radius:9px;gap:6px}
.hero{position:relative;isolation:isolate;overflow:hidden;background:linear-gradient(105deg,#e9f2e4,#f1f5e4 60%,#f4efda);border:1px solid #dce5d2;border-radius:23px;padding:26px 35px}
.scenery{position:absolute;z-index:-1;right:0;bottom:0;width:54%;max-height:100%;height:auto}
h1{font:700 39px/1.35 var(--serif);letter-spacing:2px}.hero .flex{gap:16px}
.flag{border:1px solid #ead4ae;border-radius:30px;padding:3px 10px;background:#fff7e6;font-size:13px;color:#8b4d24;font-weight:600}
.hero p{max-width:55%;margin:7px 0 13px;font-size:15px;color:#415c4b}
.total{gap:20px;font-size:14px;color:#46624c}.total b{font:700 24px Georgia,serif;color:var(--leaf);margin-right:5px}
.total span+span{border-left:1px solid #c3d2ba;padding-left:20px}
.tools{margin:19px 0;gap:12px}.search,select,.control{border:1px solid #cfdaca;background:var(--white);border-radius:11px;min-height:46px}
.search{padding:0 15px;flex:1;min-width:0;color:var(--muted)}
.search:focus-within{outline:2px solid var(--leaf)}.search input{width:100%;min-width:0;height:44px;background:none;border:0;color:var(--ink)}
.search input:focus{outline:0}select,.control{padding:8px 14px;color:var(--leaf);font-size:15px}
.layout{display:grid;grid-template-columns:244px minmax(0,1fr);align-items:start;gap:23px}
aside,.sheet{border:1px solid var(--line);background:var(--white);border-radius:17px;overflow:hidden}
aside{position:sticky;top:14px;align-self:start}
aside .info{padding:16px 18px 13px;border-bottom:1px solid var(--line);font-size:14px}
small,.sub{font-size:14px;color:var(--muted)}
#stages{padding:6px;max-height:min(75vh,770px);overflow:auto;scrollbar-color:#c0d2bc transparent}
.step{width:100%;text-align:left;padding:9px 12px;gap:7px;line-height:1.55;border-radius:10px;font-size:15px}
.step+.step{margin-top:3px}.step span:last-child{margin-left:auto;font-size:13px;color:var(--muted)}
.step .minor{width:32px;color:var(--muted);font:13px ui-monospace,monospace}
.step[aria-current=true],.step[aria-current=true]:hover{background:var(--leaf);color:white;font-weight:600}
.step[aria-current=true] span{color:white}
.headline{flex-wrap:wrap;padding:15px 21px 16px;border-bottom:1px solid var(--line)}
#summary{color:var(--muted);font-size:14px}.stepper{gap:7px}
.stepper button{display:flex;align-items:center;gap:5px;color:var(--leaf);font-size:14px;min-height:39px;padding:6px 12px;border-radius:10px;border:1px solid #d7e0d0;background:var(--white)}
.stageTitle{background:#eaf1e5;padding:17px 22px 6px;flex-wrap:wrap;gap:12px}
.stageTitle h2{font:700 23px/1.4 var(--serif)}
.code{font:600 15px/1.5 ui-monospace,monospace;color:var(--leaf);letter-spacing:-.3px}
.stageTitle .code{font-size:17px}
.version,.column{display:grid;grid-template-columns:96px minmax(140px,.84fr) minmax(0,1.7fr);align-items:baseline;gap:12px;padding:18px 22px;border-bottom:1px dashed #dce3d8;overflow-wrap:anywhere}
.version:last-child{border-bottom:none}
.version h4{font-weight:600;font-size:16px;line-height:1.6}
.version p{font-size:15px;color:#425b4b;line-height:1.78}
.version span.code{position:relative;padding-left:14px}
.version span.code:before{content:"";background:#86a88b;width:6px;height:6px;border-radius:50%;position:absolute;top:9px;left:0}
.column{font-size:13px;background:#f6f8f1;padding:9px 22px;color:var(--muted);border-bottom:1px solid var(--line)}
article:hover{background:#f8faf3}
mark{background:#fae3a8;color:#513d18;border-radius:2px}
.empty{text-align:center;padding:58px 16px;color:var(--muted)}.empty strong{display:block;margin-bottom:4px;color:var(--ink)}
#versions section+section{border-top:1px solid var(--line)}
.mobile-label{display:none}
footer{color:var(--muted);font-size:13px;padding:18px 0 25px;flex-wrap:wrap}
footer button{color:var(--leaf);min-height:40px;padding:0 8px}
.policy,.branchTitle,.goal,.choices{display:flex;align-items:center;gap:10px}
.policy{justify-content:space-between;padding:15px 5px 0;color:var(--muted);font-size:14px}
.policy strong,.policy a,.stageTitle a{color:var(--leaf);white-space:nowrap}
.policy a:hover,.stageTitle a:hover{text-decoration:underline}
.policy+.tools{margin-top:12px}
.stageTitle a{margin-left:auto;font-size:14px}
.goal{padding:0 22px 16px;background:#eaf1e5;font-size:15px;color:#3b5945}
.choices{flex-wrap:wrap;gap:8px;padding:14px 22px;border-bottom:1px solid var(--line)}
.choices a{border:1px solid #dbe5d8;border-radius:20px;padding:5px 12px;font-size:14px;color:#355d46}
.choices a:hover{background:var(--soft)}
.choices a[aria-current=true]{background:#dbebd3;border-color:#a4c394;color:#224b33}
.branchTitle{padding:16px 22px 11px;font-weight:650;font-size:17px}
.branchTitle small{margin-left:auto;font-weight:400}
.version+.branchTitle{border-top:1px solid var(--line)}
.step[data-stage=v0]{border-bottom:1px dashed var(--line);margin-bottom:4px}
@media(max-width:990px){
.layout{grid-template-columns:205px minmax(0,1fr);gap:14px}
.step{padding:10px 7px;font-size:14px;gap:3px}
.version{grid-template-columns:87px 1fr;gap:6px 10px}.version p{grid-column:2}.column{display:none}
.mobile-label{display:inline-block;color:var(--muted);font-size:13px;margin-right:10px}
.hero{padding:22px 25px}.scenery{width:43%}.hero p{max-width:70%}
.policy{align-items:flex-start}.total span+span{padding-left:10px}.total{gap:10px}
}
@media(max-width:730px){
main,header,footer{width:calc(100% - 26px)}header{height:63px;gap:0}
.brand{gap:5px}.brand b{font-size:21px}.brand span,nav svg,aside{display:none}.brand svg{width:32px;height:32px}
nav{gap:0}nav a{padding:9px 6px;font-size:14px}
.policy{padding:10px 2px 0;font-size:13px;display:block}.policy a{margin-left:6px}
.hero{border-radius:16px;padding:16px 14px 12px}.hero .flex{gap:7px;flex-wrap:wrap}h1{font-size:24px;letter-spacing:0}
.hero p{font-size:13px;max-width:100%;margin:7px 0 8px}.flag{font-size:11px;padding:2px 6px}
.scenery{display:none}
.total{gap:6px;font-size:12px}.total span+span{padding-left:6px}.total b{font-size:17px;margin-right:2px}
.tools{display:grid;grid-template-columns:minmax(0,1fr) auto;margin:13px 0;gap:8px}
.search{grid-column:1/-1;padding:0 11px}.search input{font-size:16px}
select,.control{min-height:43px;max-width:100%}
.layout{display:block}.headline{padding:11px 13px;gap:7px}.stepper{gap:5px}.stepper button{font-size:13px;padding:7px;min-height:42px}
#summary{font-size:13px}.stageTitle{padding:12px 13px 5px;gap:8px}.goal{font-size:14px;padding:0 13px 12px}.stageTitle h2{font-size:19px}.stageTitle a{font-size:13px}
.choices{gap:6px;padding:11px 13px}.choices a{padding:4px 9px;font-size:13px}
.branchTitle{padding:11px 13px 0;gap:7px;font-size:16px}.branchTitle small{font-size:12px}
.version h4{font-size:15px}
.version{padding:16px 14px;grid-template-columns:75px 1fr;gap:6px}
.version p{grid-column:1/-1;font-size:15px;line-height:1.8}
.version .code{font-size:14px}.version span.code{padding-left:0}.version span.code:before{display:none}
footer{padding:15px 0}
}

@media(max-width:370px){h1{font-size:21px}.hero{padding:13px 10px}.flag{font-size:10px}.hero p{font-size:12px}}
.calendar{border:1px solid var(--line);background:var(--white);border-radius:13px;margin-top:14px}
.calendar summary{cursor:pointer;color:var(--leaf);font-weight:600;padding:12px 18px}
.calendar summary:focus-visible{outline:2px solid var(--leaf)}
.calendar>summary{display:flex;align-items:center;justify-content:space-between;gap:10px}
.calendar>summary::after{content:'展开 ＋';font-size:13px;white-space:nowrap}
.calendar[open]>summary::after{content:'收起 －'}
.calendar .note{padding:0 18px 15px;color:var(--muted);font-size:14px}
.batch{border-top:1px solid var(--line);scroll-margin-top:12px}
.batch summary small{float:right;font-weight:400}
.batch[open] summary{background:var(--soft)}
.batch p,.batch ol{margin:10px 20px;font-size:14px}
.batch ol{padding-left:23px;display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,290px),1fr));column-gap:28px}
.batch li{padding:5px 4px}
.batch li a,.when{text-decoration:underline;text-underline-offset:4px;text-decoration-color:#accaac;color:var(--leaf)}
.when{display:block;font-size:13px;font-weight:400;margin-top:3px}
@media(max-width:730px){.batch summary small{display:block;float:none;margin-top:4px}.calendar summary{padding:12px}.calendar .note,.batch p{font-size:13px}.calendar>summary{font-size:14px}.hero p{max-width:100%}}
</style>
</head>
<body>
<header>
 <div class="brand">
  <svg width="40" height="40" viewBox="0 0 40 40" aria-hidden="true"><path d="M20 34Q20 22 24 16" fill="none" stroke="#326b48" stroke-width="3" stroke-linecap="round"/><path d="M21 21C19 9 26 4 36 4Q37 20 21 21" fill="#327453"/><path d="M19 26Q3 25 3 10Q19 10 19 26" fill="#84a66a"/><circle cx="9" cy="32" r="3" fill="#da7848"/></svg>
  <b>秧秧</b><span>一屋小事</span>
 </div>
 <nav aria-label="相关页面">
  <a id="demo" href="journey.html"><svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="m2 11 10-9 10 9M5 10v11h14V10M10 21v-7h4v7"/></svg>家庭演示 ↗</a>
  <a href="competitors.html"><svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M3 20h18M5 17V9m7 8V4m7 13V7"/></svg>竞品调研 ↗</a>
 </nav>
</header>
<main>
 <div class="hero">
  <svg class="scenery" viewBox="0 0 575 176" aria-hidden="true">
   <circle cx="426" cy="57" r="34" fill="#f7cd7b"/>
   <path d="M117 110C211 28 272 112 344 95S490 45 575 83V176H35Z" fill="#d6e6c7"/>
   <path d="M20 176Q101 106 172 139C270 165 417 57 575 110V176Z" fill="#a9c993"/>
   <path d="M575 176V127C498 112 431 115 357 144L262 176Z" fill="#81aa7b"/>
   <g stroke="#f5ecb9" fill="none" stroke-width="2" opacity=".7"><path d="M466 176Q516 136 575 133M520 176Q549 149 575 148M392 176Q448 141 493 133"/></g>
   <g fill="none" stroke="#66876a" stroke-width="2" stroke-linecap="round"><path d="M147 60q7-4 12 2 4-8 12-8M177 42q4-3 9 1 3-5 8-5"/></g>
   <path fill="#688e5b" d="M367 136q-24-3-16-31t15-35q13-1 20 39 4 27-19 27Z"/>
   <path d="M367 98v54" stroke="#4d6a40" stroke-width="4"/>
   <path fill="#f7dfac" d="M226 95h112v57H226Z"/><path fill="#fff7dd" d="m226 96 33-35 33 35v56h-66Z"/>
   <path d="M313 58V41h11v33" fill="#a55d39"/>
   <path fill="#b9603f" d="m258 53 63 2 30 44h-59Z"/>
   <path d="m217 98 41-45 36 46" fill="none" stroke="#935034" stroke-linecap="round" stroke-width="7"/>
   <path d="M249 152v-24a10 10 0 0 1 20 0v24" fill="#836348"/>
   <path fill="#6d9275" d="M305 112h18v17h-18Z"/><path d="M314 112v17M305 121h18" stroke="#f8ecc6" stroke-width="2"/>
   <circle cx="258" cy="90" r="6" fill="#8fa783"/>
   <path d="M6 176Q180 126 322 148T508 176" fill="#87b07c"/>
   <path d="M242 176Q267 167 253 147h12q35 20 13 29" fill="#efdbae"/>
   <g fill="#507e55"><path d="M186 163q-25-3-22-24 18 1 22 24m2 0q-2-31 22-36-1 26-22 36m258 3q-22 1-28-22 18-2 28 22m2 0q1-30 20-34 0 25-20 34"/></g>
  </svg>
  <div class="flex"><h1>家庭成长路线图</h1><span class="flag">评审稿 2.0 · 未开发</span></div>
  <p>围绕每个人的一生，连接不同阶段的家庭关系，成为陪伴每个人成长的智能生活助手。</p>
  <div class="total"><span><b>__N__</b> 个成长阶段</span><span><b>__B__</b> 个功能分组</span><span><b>__M__</b> 项计划</span></div>
 </div>
 <div class="policy"><span><strong>秧秧完全免费</strong>，不设会员。使用 AI 只需选模型，再填对应服务商的 API Key。若有费用，由服务商直接收取。</span><a id="ai" href="#v2.4">查看 AI 设置 →</a></div>
 <details class="calendar" id="schedule">
  <summary>项目排期与验收顺序　<small>主线 16 批 · 扩展 4 批</small></summary>
  <p class="note">评审通过后启动开发。按两名全职工程师、每周净交付 __CAP__ 人日估算，日期可调整，未承诺上线。点开批次，按顺序查看每项验收条件。</p>
  <div id="batches"></div>
 </details>
 <div class="tools">
  <label class="search"><svg width="20" height="20" viewBox="0 0 24 24" aria-hidden="true" stroke="currentColor" fill="none" stroke-width="2"><circle cx="10" cy="10" r="7"/><path d="m15 15 7 7"/></svg>
  <input id="search" type="search" autocomplete="off" aria-label="搜索全部阶段" placeholder="搜索所有版本、功能或验收条件"></label>
  <select id="stage" aria-label="筛选阶段"><option value="">全部阶段</option></select>
  <button class="control" id="reset">重置</button>
 </div>
 <div class="layout">
  <aside><div class="info"><strong>成长主线</strong><small>计划数</small></div><div id="stages"></div></aside>
  <div class="sheet">
   <div class="headline">
    <div id="summary" role="status"></div>
    <div class="stepper"><button id="prev">← 上一阶段</button><button id="next">下一阶段 →</button></div>
   </div>
   <div id="versions"></div>
  </div>
 </div>
</main>
<footer><span>规划中，尚未发布。美柚等其他 App 的历史数据迁入暂缓。</span><button id="top">回到顶部 ↑</button></footer>
<noscript>请在浏览器中允许脚本运行，以查看离线版本列表。</noscript>
<script type="application/json" id="data">__PLAN__</script>
<script type="application/json" id="dates">__DATES__</script>
<script>
'use strict';
const $=id=>document.getElementById(id);
const plan=JSON.parse($('data').textContent);
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const batches=JSON.parse($('dates').textContent);
const changes=new Map(plan.flatMap(p=>p.branches.flatMap(b=>b.rows.map(r=>[r.tag,r.change]))));
const assigned=new Map(batches.flatMap(b=>b.tags.map(t=>[t,b.id])));
$('batches').innerHTML=batches.map(b=>
 '<details class="batch" id="'+esc(b.id)+'"><summary>'+esc(b.id)+'　'+esc(b.name)+
 '<small>'+esc(b.start)+' 至 '+esc(b.end)+'　'+b.weeks+' 周'+(b.count?'　'+b.count+' 项':'')+'</small></summary>'+
 '<p>'+esc(b.goal)+'</p><p class="sub">牵头　'+esc(b.owner)+'　　前提　'+esc(b.pre)+'　　核对　'+esc(b.tests)+'</p>'+
 (b.count?'<ol>'+b.tags.map(tag=>'<li><a href="#'+esc(tag)+'">'+esc(tag)+'　'+esc(changes.get(tag))+'</a></li>').join('')+'</ol>':'')+
 '</details>').join('');
const select=$('stage'),search=$('search');
const initial=plan[1]?.id||plan[0].id;
let visible=[],query='',active='',branch='';
for(const p of plan)select.add(new Option(p.id+' · '+p.name,p.id));
function highlight(s){
 if(!query)return esc(s);
 const i=s.toLowerCase().indexOf(query);
 return i===-1?esc(s):esc(s.slice(0,i))+'<mark>'+esc(s.slice(i,i+query.length))+'</mark>'+esc(s.slice(i+query.length));
}
function step(id,label,n){
 return '<button data-stage="'+id+'" class="step" aria-current="'+(select.value===id)+'">'+
 (id?'<span class="minor">'+id+'</span>':'')+esc(label)+'<span>'+n+'</span></button>';
}
const size=p=>p.branches.reduce((sum,b)=>sum+b.rows.length,0);
function group(p){
 const example=branch==='v9.2'?'members.html#next':p.id==='v7'?'members.html#assisted':p.id==='v9'?'members.html#next':'';
 const onward=example?'<a href="'+example+'">'+(p.id==='v7'?'体验孩子登录':'体验下一代建家')+' ↗</a>':'';
 const demo=p.id==='v0'?'<a href="members.html">体验建家流程 ↗</a>':'<a href="journey.html#'+p.id+'">体验这一阶段 ↗</a>';
 const choices=query?'':'<div class="choices" aria-label="选择功能分组"><a href="#'+p.id+'" aria-current="'+(!branch)+'">全部</a>'+
   plan.find(s=>s.id===p.id).branches.map(b=>'<a href="#'+b.id+'" aria-current="'+(branch===b.id)+'">'+esc(b.name)+'</a>').join('')+'</div>';
 return '<section><div class="stageTitle"><span class="code">'+highlight(p.id)+'</span><h2>'+highlight(p.name)+'</h2>'+demo+'</div>'+
  '<p class="goal">'+esc(p.goal)+'</p>'+onward+choices+p.branches.map(b=>
   '<h3 class="branchTitle"><span class="code">'+highlight(b.id)+'</span>'+highlight(b.name)+'<small>'+b.rows.length+' 项</small></h3>'+
   '<div class="column"><span>计划版本</span><span>本次增加</span><span>验收条件</span></div>'+
   b.rows.map(r=>'<article class="version" data-tag="'+r.tag+'"><span class="code">'+highlight(r.tag)+'</span><h4>'+highlight(r.change)+'<a class="when" href="#'+assigned.get(r.tag)+'">'+assigned.get(r.tag)+' · 查看排期</a></h4><p><span class="mobile-label">验收</span>'+highlight(r.check)+'</p></article>').join('')
  ).join('')+'</section>';
}
function render(){
 const exact=/^v\d+(?:\.\d+){0,2}$/.test(query);
 visible=plan.map(p=>({...p,branches:p.branches.map(b=>({...b,rows:b.rows.filter(r=>{
  if(exact)return [p.id,b.id,r.tag].includes(query);
  return [p.name,b.name,r.tag,r.change,r.check].some(v=>v.toLowerCase().includes(query));
 })})).filter(b=>b.rows.length)})).filter(p=>p.branches.length);
 const shown=visible.filter(p=>!active||p.id===active).map(p=>branch?{...p,branches:p.branches.filter(b=>b.id===branch)}:p);
 const count=shown.reduce((n,p)=>n+size(p),0);
 const all=visible.reduce((n,p)=>n+size(p),0);
 select.value=active;
 for(const option of select.options)option.disabled=!!option.value&&!visible.some(p=>p.id===option.value);
 $('demo').href=active==='v0'?'members.html':'journey.html'+(active?'#'+active:'');
 const idx=visible.findIndex(p=>p.id===active);
 const inSteps=$('stages').contains(document.activeElement);
 $('stages').innerHTML=step('','全部阶段',all)+visible.map(p=>step(p.id,p.name,size(p))).join('');
 const current=$('stages').querySelector('[aria-current=true]');
 if(current){
  if(inSteps)current.focus({preventScroll:true});
  const box=$('stages'),a=current.getBoundingClientRect(),b=box.getBoundingClientRect();
  if(a.bottom>b.bottom||a.top<b.top)box.scrollTop+=a.top-b.top-box.clientHeight/2;
 }
 $('prev').disabled=idx<=0;
 $('next').disabled=!visible.length||idx===visible.length-1;
 $('next').textContent=active?'下一阶段 →':'首个阶段 →';
 $('summary').textContent=(query?'找到 ':branch?branch+' · ':active==='v0'?'准备期 · ':active?'第 '+active.slice(1)+' 阶段 · ':'全部 ')+count+' 项';
 $('versions').innerHTML=shown.map(group).join('')||
  '<div class="empty"><strong>没有找到相关版本</strong>试试其他关键词，或重置筛选。</div>';
}
function readRoute(){
 const key=location.hash.slice(1);
 const batch=batches.find(b=>b.id===key);
 const calendar=key==='schedule'||!!batch;
 $('schedule').open=calendar;
 if(calendar){
   if(!visible.length){query=search.value='';active=initial;branch='';render();}
   if(batch)$(key).open=true;
   requestAnimationFrame(()=>$(key).scrollIntoView({block:'start'}));
   return;
 }
 if(/^v\d+\.\d+\.\d+$/.test(key)){
   query=search.value=key;active=branch='';render();return;
 }
 const stage=plan.find(p=>p.id===key||p.branches.some(b=>b.id===key));
 active=stage?.id??(key==='all'?'':initial);
 branch=stage&&key!==active?key:'';
 query=search.value='';
 render();
}
function scrollToTools(){
 const tools=document.querySelector('.tools');
 if(tools.getBoundingClientRect().top<0)tools.scrollIntoView({block:'start'});
}
function choose(id){
 if(query){active=id;render();}
 else if(location.hash.slice(1)===(id||'all'))readRoute();
 else location.hash=id||'all';
 scrollToTools();
}
function shift(offset){
 const idx=visible.findIndex(p=>p.id===active);
 const next=visible[idx+offset];
 if(next)choose(next.id);
}
$('prev').onclick=()=>shift(-1);
$('next').onclick=()=>shift(1);
select.onchange=()=>choose(select.value);
$('stages').onclick=e=>{
 const btn=e.target.closest('[data-stage]');
 if(btn)choose(btn.dataset.stage);
};
search.oninput=()=>{
 query=search.value.trim().toLowerCase();
 if(!query){
  if(/^#v\d+\.\d+\.\d+$/.test(location.hash))location.hash=location.hash.split('.').slice(0,2).join('.');
  else readRoute();
  return;
 }
 active=branch='';
 render();
};
$('ai').onclick=()=>{if(location.hash==='#v2.4')readRoute();};
$('reset').onclick=()=>{query='';choose(initial);};
$('top').onclick=()=>window.scrollTo(0,0);
window.addEventListener('hashchange',()=>{readRoute();if(!$('schedule').open)scrollToTools();});
document.addEventListener('keydown',e=>{
 if(e.altKey||e.metaKey||e.ctrlKey||e.target.matches('input,select'))return;
 if(e.key==='ArrowLeft')shift(-1);
 if(e.key==='ArrowRight')shift(1);
});
readRoute();
</script>
</body>
</html>
"""


if __name__ == "__main__":
    from schedule import schedule
    spec = json.loads((ROOT / "docs/batches.json").read_text(encoding="utf-8"))
    stages = roadmap(SOURCE.read_text(encoding="utf-8"))
    dates = json.dumps(schedule(stages, spec), ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    branches = [b for s in stages for b in s["branches"]]
    count = sum(len(b["rows"]) for b in branches)
    data = json.dumps(stages, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    html = (PAGE.replace("__N__", str(len(stages) - 1))
            .replace("__B__", str(len(branches)))
            .replace("__M__", str(count))
            .replace("__DATES__", dates)
            .replace("__CAP__", str(spec['weeklyDays']))
            .replace("__PLAN__", data))
    TARGET.write_text(html, encoding="utf-8")
    print(f"准备期 + {len(stages)-1} 个阶段，{len(branches)} 个功能分组，{count} 项计划 → {TARGET}")
