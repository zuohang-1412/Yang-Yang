"""Build the offline board from the roadmap, review decisions and delivery plan."""
from html import escape
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "ROADMAP.md"
TARGET = ROOT / "docs" / "versions.html"


def cells(line):
    return [c.strip().replace(r"\|", "|") for c in re.split(r"(?<!\\)\|", line[1:].rstrip("|"))]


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
            row = cells(line)
            if len(row) != 4 or not all(row) or not re.fullmatch(r"v\d+\.\d+\.\d+", row[1]) or not re.fullmatch(r"v0\.\d+\.\d+", row[0]):
                raise ValueError(f"第 {number} 行需要开发版本、功能编号、唯一增量、通过条件四列")
            release, tag, change, check = row
            if not branch or tag.rpartition(".")[0] != branch["id"] or tag in seen:
                raise ValueError(f"第 {number} 行的版本重复或不属于当前分组 {tag}")
            seen.add(tag)
            branch["rows"].append(dict(tag=tag, release=release, change=change, check=check))
        elif stage and not branch and line.strip() and not stage["goal"]:
            stage["goal"] = line.strip()
    if not stages or any(not s["goal"] or not s["branches"] or
                         any(not b["rows"] for b in s["branches"]) for s in stages):
        raise ValueError("每个大版本都需要目标、功能分组和具体的验收项")
    return stages


def review(text):
    """Read the D and S decision tables and count the separate acceptance cases."""
    baseline = re.search(r"^\*\*(产品基线 [\d.]+) · ([^*]+)\*\*", text, re.M)
    if not baseline:
        raise ValueError("review.md 缺少产品基线版本与日期")
    decisions, cases = {}, set()
    for line in text.splitlines():
        match = re.match(r"^\| ([A-Z]\d{2})\s", line)
        if not match:
            continue
        code = match[1]
        if code in cases or code in decisions:
            raise ValueError(f"review.md 编号重复 {code}")
        if code[0] not in "DS":
            cases.add(code)
            continue
        row = cells(line)
        if code.startswith("D"):
            _, title, decision, note = row
        else:
            subject, decision, note = row
            title = subject[len(code):].strip()
        status = re.fullmatch(r"\*\*(已确认[^*]+)\*\*\s*(.+)", decision)
        if not status or not title or not note:
            raise ValueError(f"review.md 决策 {code} 缺少确认记录、标题或说明")
        decisions[code] = (title, status[1], status[2], note)
    done = re.findall(r"^## ([A-Z]\d{2}) 实测$", text, re.M)
    if len(done) != len(set(done)) or set(done) - cases:
        raise ValueError("实测记录中有重复编号或未列入评审案例的编号")
    return baseline.groups(), decisions, len(cases), len(done)


def traceability(prd, review_text, branches):
    """Connect each decision to the same groups and examples as the PRD index."""
    names = {b["id"]: b["name"] for b in branches}
    examples = {}
    for line in review_text.splitlines():
        if re.match(r"^\| [ABCEFG]\d{2} ", line):
            label, action, result, *excluded = cells(line)
            code = label.split()[0]
            caution = "。需排除的情形包括" + excluded[0] if excluded else ""
            examples[code] = f'<p><b>{escape(code)}　{escape(action)}</b><br>{escape(result + caution)}</p>'
    mapping = {}
    for line in prd.splitlines():
        if not re.match(r"^\| [DS]\d{2} \|", line):
            continue
        code, _, groups, cases = cells(line)
        links = "　".join(f'<a href="#{group}">{group} {escape(names[group])}</a>'
                         for group in groups.split(" / "))
        case_ids = []
        for item in cases.split(" / "):
            first, *end = item.split("–")
            last = end[0] if end else first
            if first[0] != last[0] or first > last:
                raise ValueError(f"PRD.md 案例范围有误 {item}")
            case_ids.extend(f"{first[0]}{n:02d}" for n in range(int(first[1:]), int(last[1:]) + 1))
        details = "".join(examples[key] for key in case_ids)
        mapping[code] = (f'<p class="sub">{links}</p><details class="examples">'
                         f'<summary>查看验收案例 · {escape(cases)}</summary>{details}</details>')
    return mapping


def decision_panel(decisions, mapping):
    """Native disclosures keep individual decisions readable without JavaScript."""
    if decisions.keys() != mapping.keys():
        raise ValueError("PRD.md 与 review.md 决策编号不一致")
    sections = []
    for prefix, title, label in (("D", "基础规则", "影响范围"), ("S", "专项方案", "上线前复核")):
        keys = sorted(code for code in decisions if code.startswith(prefix))
        if not keys:
            raise ValueError(f"review.md 缺少{title}")
        sections.append(f'<h3 class="branchTitle">{title}<small>{len(keys)} 项</small></h3>')
        for code in keys:
            subject, status, body, note = map(escape, decisions[code])
            sections.append(
                f'<details class="decision" id="{code}"><summary>'
                f'<span class="code">{code}</span> {subject}</summary>'
                f'<p>{body}</p><p class="sub"><b>{label}</b>　{note}</p>'
                f'{mapping[code]}<p class="sub">{status}　<a href="#{code}">本条链接</a></p></details>'
            )
    return "\n".join(sections)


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
body{margin:0;background:var(--paper);color:var(--ink);overflow-wrap:anywhere;font:16px/1.65 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft Yahei",sans-serif}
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
.total{gap:20px;flex-wrap:wrap;font-size:14px;color:#46624c}.total b{font:700 24px Georgia,serif;color:var(--leaf);margin-right:5px}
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
.branchTitle,.goal,.choices{display:flex;align-items:center;gap:10px}
.policy{display:grid;grid-template-columns:1.35fr 1fr 1fr;gap:22px;padding:14px 5px 0;color:var(--muted);font-size:14px}
.policy a,.stageTitle a,.calendar a{color:var(--leaf)}
.policy a{font-weight:600;margin-right:6px}
.policy a:hover,.stageTitle a:hover,.calendar a:hover{text-decoration:underline}
.stageTitle a{margin-left:auto;font-size:14px}
.goal{padding:0 22px 16px;background:#eaf1e5;font-size:15px;color:#3b5945}
.choices{flex-wrap:wrap;gap:8px;padding:14px 22px;border-bottom:1px solid var(--line)}
.choices a{border:1px solid #dbe5d8;border-radius:20px;padding:5px 12px;font-size:14px;color:#355d46}
.choices a:hover{background:var(--soft)}
.choices a[aria-current=true]{background:#dbebd3;border-color:#a4c394;color:#224b33}
.branchTitle{padding:16px 22px 11px;font-weight:650;font-size:17px}
.branchTitle small{margin-left:auto;font-weight:400;flex:none}
.version+.branchTitle{border-top:1px solid var(--line)}
.step[data-stage=v0]{border-bottom:1px dashed var(--line);margin-bottom:4px}
@media(max-width:990px){
.layout{grid-template-columns:205px minmax(0,1fr);gap:14px}
.step{padding:10px 7px;font-size:14px;gap:3px}
.version{grid-template-columns:87px 1fr;gap:6px 10px}.version p{grid-column:2}.column{display:none}
.mobile-label{display:inline-block;color:var(--muted);font-size:13px;margin-right:10px}
.hero{padding:22px 25px}.scenery{width:43%}.hero p{max-width:70%}
.policy{gap:16px}.total span+span{padding-left:10px}.total{gap:10px}
}
@media(max-width:730px){
main,header,footer{width:calc(100% - 26px)}header{height:63px;gap:0}
.brand{gap:5px}.brand b{font-size:21px}.brand span,nav svg,aside{display:none}.brand svg{width:32px;height:32px}
nav{gap:0}nav a{padding:9px 6px;font-size:14px}
.policy{grid-template-columns:1fr;padding:10px 2px 0;font-size:13px;gap:6px}
.hero{border-radius:16px;padding:16px 14px 12px}.hero .flex{gap:7px;flex-wrap:wrap}h1{font-size:24px;letter-spacing:0}
.hero p{font-size:13px;max-width:100%;margin:7px 0 8px}.flag{font-size:11px;padding:2px 6px}
.scenery{display:none}
.total{gap:6px;font-size:12px}.total span+span{padding-left:6px}.total b{font-size:17px;margin-right:2px}
.tools{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr) auto;margin:13px 0;gap:8px}
.search{grid-column:1/-1;padding:0 11px}.search input{font-size:16px}
select,.control{min-height:43px;max-width:100%;min-width:0;padding:8px;font-size:14px}
.layout{display:block}.headline{padding:11px 13px;gap:7px}.stepper{gap:5px}.stepper button{font-size:13px;padding:7px;min-height:42px}
#summary{font-size:13px}.stageTitle{padding:12px 13px 5px;gap:8px}.goal{font-size:14px;padding:0 13px 12px}.stageTitle h2{font-size:19px}.stageTitle a{font-size:13px}
.choices{gap:6px;padding:11px 13px}.choices a{padding:4px 9px;font-size:13px}
.branchTitle{padding:11px 13px 0;gap:7px;font-size:16px}.branchTitle small{font-size:12px}
.version h4{font-size:15px}
.version{padding:16px 14px;grid-template-columns:75px minmax(0,1fr);gap:6px}
.version p{grid-column:1/-1;font-size:15px;line-height:1.8}
.version .code{font-size:14px}.version span.code{padding-left:0}.version span.code:before{display:none}
footer{padding:15px 0}
}

@media(max-width:370px){
h1{font-size:21px}.hero{padding:13px 10px}.flag{font-size:10px}.hero p{font-size:12px}
.total{display:grid;grid-template-columns:1fr 1fr;row-gap:0}.total span:nth-child(odd){border:none;padding:0}
}
.calendar{border:1px solid var(--line);background:var(--white);border-radius:13px;margin-top:12px;scroll-margin-top:12px}
.calendar summary{cursor:pointer;color:var(--leaf);font-weight:600;padding:12px 18px}
.calendar summary:focus-visible{outline:2px solid var(--leaf)}
.calendar>summary{display:flex;align-items:center;gap:10px}
.calendar>summary small{font-weight:400}
.calendar>summary::after{content:'展开 ＋';margin-left:auto;font-size:13px;white-space:nowrap}
.calendar[open]>summary::after{content:'收起 －'}
.calendar .note{padding:0 18px 15px;color:var(--muted);font-size:14px}
.batch,.decision{border-top:1px solid var(--line);scroll-margin-top:12px}
.batch summary small{display:inline-block;margin-left:14px;font-weight:400}
.batch[open] summary,.decision[open]>summary{background:var(--soft)}
.calendar .branchTitle{background:#f6f8f1;font-size:15px;padding:10px 18px;border-top:1px solid var(--line)}
.decision .code{margin-right:6px}
.batch p,.batch ol,.decision p{margin:10px 20px;font-size:14px}
.decision summary{font-size:15px;font-weight:500}
.decision a[href^="#v"]{display:inline-block;padding:4px 0}
.examples summary{font-size:14px;padding-block:6px}
.examples p{line-height:1.65}
.decision p:first-of-type{font-size:15px}
.decision a,.calendar .note a{text-decoration:underline;text-underline-offset:3px}
.batch ol{padding-left:23px;display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,290px),1fr));column-gap:28px}
.batch li{padding:5px 4px}
.batch li a,.when{text-decoration:underline;text-underline-offset:4px;text-decoration-color:#accaac;color:var(--leaf)}
.when{display:block;font-size:13px;font-weight:400;margin-top:3px}
@media(max-width:730px){
.calendar summary{padding:12px}.calendar .note,.batch p{font-size:13px}
.calendar>summary{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:1px 6px;font-size:14px}
.calendar>summary::after{grid-column:2;grid-row:1/3}
.calendar>summary small{grid-column:1;font-size:12px}
.batch summary small{display:block;margin:4px 0 0;font-size:12px}
.batch p,.decision p,.batch ol{margin:10px 12px}
.calendar .note,.calendar .branchTitle{padding-inline:12px}
}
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
  <div class="flex"><h1>家庭成长路线图</h1><span class="flag">__BASELINE__ · __STATUS__</span></div>
  <p>围绕每个人的一生，连接不同阶段的家庭关系，成为陪伴每个人成长的智能生活助手。</p>
  <div class="total"><span><b>__N__</b> 个成长阶段</span><span><b>__B__</b> 个功能分组</span><span><b>__M__</b> 项计划</span><span>正式验收 <b>__DONE__</b> 项</span></div>
 </div>
 <div class="policy">
  <p><a href="prototype.html">体验秧秧交互原型 →</a>从向阳小家开始，试一试记一笔、安排周末、邀请家人和迁移文件。<a href="prototype.html#review">六项交互已确认</a> · <a href="prototype.html#storage">体验备份与换机</a></p>
  <p><a href="#S06">所有功能免费 →</a>每个账号独享 5 GB 免费云空间。秧秧仅对自愿扩容收费。首期固定容量暂按个人 50 GB、家庭共享 200 GB 测算，价格未定。</p>
  <p><a href="#v1.16">智能存储管理 →</a>查找重复影像，迁移后核验副本。删除原件须本人确认。共享容量不开放私人资料。</p>
  <p><a id="ai" href="#v2.4">AI 设置 →</a>本机提醒无需 AI。选模型、填自己的 API Key 即可使用外部 AI。第三方 AI 或存储服务可能另行计费。</p>
 </div>
 <details class="calendar" id="decisions">
  <summary>产品决策 · __DECISION_COUNT__ 项已确认<small>个人与家庭核心 → 亲友空间 → 生活社区</small></summary>
  <p class="note">__REVIEW_DATE__　产品基线已确认，上线前仍需逐项复核。<a href="#decisions">全部决策链接</a></p>
  <div class="choices" aria-label="常用决策"><a href="#D07">存储与恢复</a><a href="#D12">AI 与费用</a><a href="#S04">分阶段开放</a><a href="#S06">智能存储管理</a></div>
  __DECISIONS__
 </details>
 <details class="calendar" id="schedule">
  <summary>项目排期与验收顺序<small>M00 · 主线 __MAIN__ 批 · 扩展 __EXTRA__ 批</small></summary>
  <p class="note">交付版本与功能编号分列，功能编号用于追溯。正式版须全部功能及双端真机等验收通过并经负责人确认。当前按里程碑交付，无预设完成日期。下列日期仅为 2.1 历史测算（__START__ 至 __END__，每周净交付 __CAP__ 人日，含准备与扩展共 __WEEKS__ 周）。跨阶段案例已实测 __TESTED__ / __CASES__，待实测 __PENDING__ 个。展开批次查看依赖与顺序，点击版本查看验收条件。</p>
  <div class="choices" aria-label="排期节点">
   <a href="#schedule">排期总览</a><a href="#M00">开工准备</a><a href="#M01">P0 · 首次试用 __P0__ 项</a>
   <a href="#M08">P1 · 完善核心 __P1__ 项</a><a href="#X01">P2 · 扩展 __P2__ 项，从亲友空间开始</a><a href="#X04">最后开放生活社区</a>
  </div>
  <div id="batches"></div>
 </details>
 <div class="tools">
  <label class="search"><svg width="20" height="20" viewBox="0 0 24 24" aria-hidden="true" stroke="currentColor" fill="none" stroke-width="2"><circle cx="10" cy="10" r="7"/><path d="m15 15 7 7"/></svg>
  <input id="search" type="search" autocomplete="off" aria-label="搜索全部阶段" placeholder="搜索所有版本、功能或验收条件"></label>
  <select id="stage" aria-label="筛选阶段"><option value="">全部阶段</option></select>
  <select id="order" aria-label="阶段内排序"><option value="batch">按交付批次</option><option value="group">按功能分组</option></select>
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
<footer><span>验收范围见版本记录。美柚等其他 App 的历史数据迁入暂缓。</span><button id="top">回到顶部 ↑</button></footer>
<noscript>请在浏览器中允许脚本运行，以查看离线版本列表。</noscript>
<script type="application/json" id="data">__PLAN__</script>
<script type="application/json" id="dates">__DATES__</script>
<script>
'use strict';
const $=id=>document.getElementById(id);
const plan=JSON.parse($('data').textContent);
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const batches=JSON.parse($('dates').textContent);
const changes=new Map(plan.flatMap(p=>p.branches.flatMap(b=>b.rows.map(r=>[r.tag,r.release+'　'+r.change]))));
const assigned=new Map(batches.flatMap(b=>b.tags.map(t=>[t,b.id])));
$('batches').innerHTML=batches.map(b=>
 '<details class="batch" id="'+esc(b.id)+'"><summary>'+esc(b.id)+'　'+esc(b.name)+
 '<small>'+esc(b.start)+' 至 '+esc(b.end)+'　'+b.weeks+' 周'+(b.count?'　'+b.count+' 项':'')+'</small></summary>'+
 '<p>'+esc(b.goal)+'</p><p class="sub">牵头　'+esc(b.owner)+'　　前提　'+esc(b.pre)+'　　核对　'+esc(b.tests)+'</p>'+
 (b.days&&b.estimate?'<p class="sub">预计 '+b.days+' 人日　'+
  (b.days>b.baseDays?'原估 '+b.baseDays+' 人日，本轮增加 '+(b.days-b.baseDays)+' 人日。':'')+esc(b.estimate)+'</p>':'')+
 (b.count?'<ol>'+b.tags.map(tag=>'<li><a href="#'+esc(tag)+'">'+esc(changes.get(tag))+'</a></li>').join('')+'</ol>':'')+
 '</details>').join('');
const select=$('stage'),search=$('search'),order=$('order');
const initial=plan[0].id;
const releaseIds=new Set(plan.flatMap(p=>p.branches.flatMap(b=>b.rows.map(r=>r.release))));
let featureLink=false;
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
function displayGroups(p){
 if(order.value==='group')return p.branches;
 const rows=new Map(p.branches.flatMap(b=>b.rows.map(r=>[r.tag,r])));
 return batches.map(b=>({id:b.id,name:b.name,rows:b.tags.map(t=>rows.get(t)).filter(Boolean)}))
   .filter(b=>b.rows.length);
}
function group(p){
 const example=branch==='v9.2'?'members.html#next':p.id==='v7'?'members.html#assisted':p.id==='v9'?'members.html#next':'';
 const onward=example?'<a href="'+example+'">'+(p.id==='v7'?'体验孩子登录':'体验下一代建家')+' ↗</a>':'';
 const demo=p.id==='v0'?'<a href="members.html">体验建家流程 ↗</a>':'<a href="journey.html#'+p.id+'">体验这一阶段 ↗</a>';
 const choices=query?'':'<div class="choices" aria-label="选择功能分组"><a href="#'+p.id+'" aria-current="'+(!branch)+'">全部</a>'+
   plan.find(s=>s.id===p.id).branches.map(b=>'<a href="#'+b.id+'" aria-current="'+(branch===b.id)+'">'+esc(b.name)+'</a>').join('')+'</div>';
 return '<section><div class="stageTitle"><span class="code">'+highlight(p.id)+'</span><h2>'+highlight(p.name)+'</h2>'+demo+'</div>'+
  '<p class="goal">'+esc(p.goal)+'</p>'+onward+choices+displayGroups(p).map(b=>
   '<h3 class="branchTitle"><span class="code">'+highlight(b.id)+'</span>'+highlight(b.name)+'<small>'+b.rows.length+' 项</small></h3>'+
   '<div class="column"><span>交付版本</span><span>本次增加</span><span>验收条件</span></div>'+
   b.rows.map(r=>'<article class="version" data-tag="'+r.tag+'"><span class="code">'+highlight(r.release)+'</span><h4>'+highlight(r.change)+' · 功能 '+highlight(r.tag)+(r.accepted?' · 已验收':'')+'<a class="when" href="#'+assigned.get(r.tag)+'">'+assigned.get(r.tag)+' · 查看排期</a></h4><p><span class="mobile-label">验收</span>'+highlight(r.check)+'</p></article>').join('')
  ).join('')+'</section>';
}
function render(){
 const exact=/^v\d+(?:\.\d+){0,2}$/.test(query);
 visible=plan.map(p=>({...p,branches:p.branches.map(b=>({...b,rows:b.rows.filter(r=>{
  if(exact&&!featureLink&&releaseIds.has(query))return r.release===query;
  if(exact)return [p.id,b.id,r.tag].includes(query);
  return [p.name,b.name,r.release,r.tag,r.change,r.check].some(v=>v.toLowerCase().includes(query));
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
function readRoute(clearSearch=false){
 const key=location.hash.slice(1);
 const batch=batches.find(b=>b.id===key);
 const decision=/^[DS]\d{2}$/.test(key)&&$(key);
 const calendar=key==='schedule'||!!batch;
 $('schedule').open=calendar;
 $('decisions').open=key==='decisions'||!!decision;
 if(calendar||$('decisions').open){
   if(clearSearch||!visible.length){query=search.value='';active=initial;branch='';render();}
   if(clearSearch)return;
   if(batch||decision)$(key).open=true;
   requestAnimationFrame(()=>$(key).scrollIntoView({block:'start'}));
   return;
 }
 if(/^v\d+\.\d+\.\d+$/.test(key)){
   featureLink=true;query=search.value=key;active=branch='';render();return;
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
order.onchange=render;
$('stages').onclick=e=>{
 const btn=e.target.closest('[data-stage]');
 if(btn)choose(btn.dataset.stage);
};
search.oninput=()=>{
 featureLink=false;
 query=search.value.trim().toLowerCase();
 if(!query){
  if(/^#v\d+\.\d+\.\d+$/.test(location.hash))location.hash=location.hash.split('.').slice(0,2).join('.');
  else readRoute(true);
  return;
 }
 active=branch='';
 render();
};
$('reset').onclick=()=>{order.value='batch';query='';choose(initial);};
$('top').onclick=()=>window.scrollTo(0,0);
function navigate(){
 readRoute();
 if(!$('schedule').open&&!$('decisions').open)scrollToTools();
}
window.addEventListener('hashchange',navigate);
document.addEventListener('click',e=>{
 const link=e.target.closest('a[href^="#"]');
 if(link&&link.hash===location.hash)navigate();
});
document.addEventListener('keydown',e=>{
 if(e.altKey||e.metaKey||e.ctrlKey||e.target.matches('input,select,details *'))return;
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
    review_text = (ROOT / "docs/review.md").read_text(encoding="utf-8")
    (version, date), decisions, case_count, tested = review(review_text)
    batches = schedule(stages, spec)
    main = [b for b in batches if b["id"].startswith("M") and b["count"]]
    extra = [b for b in batches if b["id"].startswith("X")]
    dates = json.dumps(batches, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    branches = [b for s in stages for b in s["branches"]]
    count = sum(len(b["rows"]) for b in branches)
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    accepted = re.findall(r"^## (v[0-9]+\.[0-9]+\.[0-9]+) ", changelog, re.MULTILINE)
    rows = {r["release"]: r for b in branches for r in b["rows"]}
    if len(rows) != count:
        raise ValueError("路线图中的交付版本重复")
    if len(accepted) != len(set(accepted)) or set(accepted) - rows.keys():
        raise ValueError("版本记录中有重复编号或未列入路线图的版本")
    for tag in accepted:
        rows[tag]["accepted"] = True
    data = json.dumps(stages, ensure_ascii=False, separators=(",", ":")).replace("<", r"\u003c")
    mapping = traceability((ROOT / "docs/PRD.md").read_text(encoding="utf-8"), review_text, branches)
    values = {
        "DONE": len(accepted), "STATUS": "开发中" if accepted else "规划中",
        "BASELINE": escape(version), "REVIEW_DATE": escape(date),
        "DECISIONS": decision_panel(decisions, mapping), "DECISION_COUNT": len(decisions), "CASES": case_count,
        "TESTED": tested, "PENDING": case_count - tested,
        "N": len(stages) - 1, "B": len(branches), "M": count,
        "MAIN": len(main), "EXTRA": len(extra),
        "P0": sum(b["count"] for b in main if b["id"] < "M08"),
        "P1": sum(b["count"] for b in main if b["id"] >= "M08"),
        "P2": sum(b["count"] for b in extra),
        "START": batches[0]["start"], "END": batches[-1]["end"],
        "WEEKS": sum(b["weeks"] for b in batches),
        "CAP": spec["weeklyDays"], "DATES": dates, "PLAN": data,
    }
    html = re.sub(r"__([A-Z0-9_]+)__", lambda m: str(values[m[1]]), PAGE)
    TARGET.write_text(html, encoding="utf-8")
    print(f"准备期 + {len(stages)-1} 个阶段，{len(branches)} 个功能分组，{count} 项计划 → {TARGET}")
