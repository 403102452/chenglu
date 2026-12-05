"""Read-only delivery tracker. Recorded evidence never substitutes for live verification."""
import datetime as dt
import hashlib
import json
from pathlib import Path

PHASES=('local','single_mac','customer_pilot')
ENVIRONMENTS={'local','staging','production','supplier'}

def read_json(path):
    p=Path(path)
    if p.is_symlink() or not p.is_file() or p.stat().st_size>1024*1024:
        raise ValueError('计划或验收记录须为不超过 1MB 的常规 JSON 文件')
    value=json.loads(p.read_text())
    if not isinstance(value,dict):raise ValueError('计划或验收记录须为 JSON 对象')
    return value

def validate_plan(plan):
    if plan.get('version')!=1 or not isinstance(plan.get('gates'),list):raise ValueError('交付计划版本无效')
    gates=plan['gates']
    if not all(isinstance(g,dict) for g in gates):raise ValueError('交付项须为对象')
    ids=[g.get('id') for g in gates]
    if any(not isinstance(x,str) or not x for x in ids) or len(set(ids))!=len(ids):raise ValueError('交付项标识缺失或重复')
    graph={g['id']:g for g in gates}
    visited=set();visiting=set();ordered=[]
    def visit(ident):
        if ident in visiting:raise ValueError('交付依赖存在循环')
        if ident in visited:return
        g=graph[ident]
        if g.get('phase') not in PHASES or not set(g.get('environments',[])) or not set(g['environments'])<=ENVIRONMENTS:raise ValueError('交付阶段或证据环境无效')
        if not isinstance(g.get('requires',[]),list):raise ValueError('交付依赖格式无效')
        visiting.add(ident)
        for dependency in g.get('requires',[]):
            if dependency not in graph:raise ValueError('交付依赖不存在')
            if PHASES.index(graph[dependency]['phase'])>PHASES.index(g['phase']):raise ValueError('较早阶段不能依赖较晚阶段')
            visit(dependency)
        visiting.remove(ident);visited.add(ident);ordered.append(g)
    for ident in ids:visit(ident)
    return ordered

def evidence_status(record,gate,root,now):
    if not isinstance(record,dict) or record.get('result')!='passed':return '未验收'
    if record.get('environment') not in gate['environments']:return '证据环境不符，不能用本地模拟代替真实验收'
    try:
        stamp=dt.datetime.fromisoformat(record['checked_at'])
        if stamp.tzinfo is None or stamp>now or (now-stamp).total_seconds()>gate.get('max_age_days',30)*86400:return '证据时间无效或需复验'
        if not isinstance(record.get('reviewer'),str) or not record['reviewer'].strip():return '未记录验收人'
        relative=Path(record['artifact'])
        if relative.is_absolute() or '..' in relative.parts:return '证据路径无效'
        candidate=root/relative
        if root.is_symlink() or any(p.is_symlink() for p in [candidate,*candidate.parents] if p!=root.parent and root in [p,*p.parents]):return '证据不接受符号链接'
        if not candidate.is_file() or not candidate.resolve().is_relative_to(root.resolve()) or candidate.stat().st_size>4*1024*1024:return '证据文件缺失或过大'
        if hashlib.sha256(candidate.read_bytes()).hexdigest()!=record.get('sha256'):return '证据摘要不匹配'
    except (KeyError,ValueError,TypeError,OSError):return '验收记录不完整'
    return '已记录通过证据'

def report(plan,evidence,root,phase='single_mac',now=None):
    if phase not in PHASES:raise ValueError('交付阶段无效')
    if evidence.get('version')!=1 or not isinstance(evidence.get('records'),dict):raise ValueError('验收记录格式无效')
    ordered=validate_plan(plan);now=now or dt.datetime.now(dt.timezone.utc);rows=[];status={}
    for g in ordered:
        state=evidence_status(evidence['records'].get(g['id']),g,Path(root),now)
        unmet=[x for x in g.get('requires',[]) if status[x]!='已记录通过证据']
        if state=='已记录通过证据' and unmet:state='已有证据，但前置项未完成'
        status[g['id']]=state
        if PHASES.index(g['phase'])<=PHASES.index(phase):
            rows.append({k:g[k] for k in ('id','title','phase','owner','next_action')}|{'status':state,'unmet_dependencies':unmet})
    pending=[r for r in rows if r['status']!='已记录通过证据']
    return {'scope':'仅核对维护人员记录的证据及依赖；不进行外部实测，不部署、不购买、不发送消息',
            'phase':phase,'recorded_requirements_met':not pending,'external_actions_performed':False,
            'recorded_passed':len(rows)-len(pending),'total':len(rows),'items':rows,
            'next_actions':[r for r in pending if not r['unmet_dependencies']]}

def markdown(value):
    names={'local':'本地框架','single_mac':'单台 Mac 实测','customer_pilot':'小规模客户交付'}
    out=['# 澄路交付状态','',f"当前检查：{names[value['phase']]}；{value['recorded_passed']}/{value['total']} 项有匹配的通过证据。",'',value['scope'],'',
         '此报告不执行部署、购买、付款或对外发送；证据齐全仅表示记录满足当前阶段要求。','',
         '| 事项 | 状态 | 负责方 | 下一步 |','| --- | --- | --- | --- |']
    for r in value['items']:
        cells=[r['title'],r['status'],r['owner'],r['next_action']]
        out.append('| '+' | '.join(str(x).replace('|',' / ').replace('\n',' ') for x in cells)+' |')
    return '\n'.join(out)+'\n'
