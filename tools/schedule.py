"""Resolve the reviewed order separately from stable feature IDs."""
import math
from datetime import date, timedelta


def schedule(stages, spec):
    groups = {g['id']: [r['tag'] for r in g['rows']] for s in stages for g in s['branches']}
    tags = {tag for ids in groups.values() for tag in ids}
    pending = set(tags)
    start = date.fromisoformat(spec['reviewStart'])
    batches = []
    for batch in spec['batches']:
        selected = []
        for key in batch['scope']:
            if key in groups:
                chosen = groups[key]
            elif '-' in key:
                first, end = key.split('-')
                prefix, begin = first.rsplit('.', 1)
                chosen = [f'{prefix}.{i}' for i in range(int(begin), int(end)+1)]
            else:
                chosen = [key]
            if not chosen:
                raise ValueError('空版本范围 ' + key)
            for tag in chosen:
                if tag not in pending:
                    raise ValueError('重复或不存在的计划 ' + tag)
                pending.remove(tag)
                selected.append(tag)
        if (batch['id'] == 'M00') != (not selected):
            raise ValueError('只有开工评审不包含应用版本')
        weeks = spec['reviewWeeks'] if not selected else math.ceil(batch['days']/spec['weeklyDays'])
        if weeks <= 0:
            raise ValueError('无效的工期')
        end = start + timedelta(weeks=weeks) - timedelta(days=1)
        batches.append(dict(batch, start=start.isoformat(), end=end.isoformat(),
                            weeks=weeks, tags=selected, count=len(selected)))
        start = end + timedelta(days=1)
    if pending:
        raise ValueError(f'未排入批次 {sorted(pending)}')
    return batches
