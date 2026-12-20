#!/usr/bin/env bash
# Isolate build artifacts; timings include process startup. Requires Python 3 and Cargo.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLACK="${CLACK:-$HOME/.local/bin/clack}" ULTRACOMPRESS_NO_UPDATE_CHECK=1
python3 - <<'PY'
import json, os, statistics, subprocess, tempfile, time
from pathlib import Path

def timed(*args):
    t = time.perf_counter()
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL)
    return time.perf_counter() - t

def local_bytes():
    return sum(p.stat().st_size for p in (Path('clack.lock'), Path('ultracompress')) if p.is_file()) + sum(p.stat().st_size for p in Path('.clack').rglob('*') if p.is_file())

with tempfile.TemporaryDirectory(prefix='uc-parity-') as d:
    root = Path(d)
    target = root/'target'
    rust = target/'release'/'ultracompress'
    cl = root/'ultracompress'
    before = local_bytes()
    ct = timed(os.environ['CLACK'],'build','--release','--no-cache','-o',cl,'.')
    print('Clack no-cache build %.3fs, repo-local build growth %d B, binary %d B' % (ct,local_bytes()-before,cl.stat().st_size),flush=True)
    f = root/'history.jsonl'
    rows = [dict(type='session',version=3,id='demo',cwd='/repo')]
    def add(id,role,content,**kw):
        rows.append(dict(type='message',id=id,parentId=rows[-1]['id'] if len(rows)>1 else None,message=dict(role=role,content=content,**kw)))
    add('goal','user','Replace twelve settings')
    for i in range(12):
        add(f'a{i}','assistant',[dict(type='toolCall',id=f'c{i}',name='Edit',arguments=dict(path=f'src/file{i:02}.txt',oldText='old',newText=f'line {i}\n"original" 🐈'))])
        add(f't{i}','toolResult',json.dumps({'ok':True,'log':'x'*8192}),toolName='Edit',toolCallId=f'c{i}')
    add('tail','user','Check the tests')
    f.write_text(''.join(json.dumps(r,ensure_ascii=False)+'\n' for r in rows))
    def run(exe,cmd,*flags):
        return subprocess.check_output([exe,cmd,'--session',f,*flags])
    flags = ['--keep','1','--policy','vcc','--vision','off']
    brief = run(cl,'compact',*flags,'--json')
    assert brief == run(cl,'compact',*flags)
    b = json.loads(brief)
    assert b['first_kept_entry_id']=='tail' and b['stats']['summarized_messages']==25 and b['stats']['savings_pct']>50
    assert '[Session Goal]' in b['summary'] and '[Files And Changes]' in b['summary'] and 'src/file11.txt' in b['summary']
    stats = json.loads(run(cl,'stats','--json'))
    assert stats['messages']==26 and stats['jsonToolResults']==12
    for i in range(12):
        hits=json.loads(run(cl,'recall','--exact','--query',f'src/file{i:02}.txt','--raw'))['hits']
        assert len(hits)==1 and hits[0]['raw']==rows[2+2*i],hits
    regex=['--query',r'src/file[0-9]+\.txt','--regex','--per-page','20']
    assert json.loads(run(cl,'recall',*regex))['total']==12
    # Recall crosses a prior cut; compaction must not re-summarize those turns.
    original=f.read_bytes()
    with f.open('a') as stream:
        print(json.dumps(dict(type='compaction',id='cut',parentId='tail',summary=b['summary'],firstKeptEntryId='tail')),file=stream)
        print(json.dumps(dict(type='message',id='tip',parentId='cut',message=dict(role='user',content='Next task'))),file=stream)
    assert json.loads(run(cl,'recall',*regex))['total']==12
    merged=json.loads(run(cl,'compact',*flags))
    assert merged['stats']['summarized_messages']==1 and merged['details']['previousSummaryUsed']
    assert 'Replace twelve settings' in merged['summary'] and 'src/file11.txt' in merged['summary']
    f.write_bytes(original)
    print('PASS deterministic VCC, stats, exact raw edits 12/12, regex 12/12',flush=True)
    rt=timed('cargo','build','--quiet','--locked','--release','--target-dir',target)
    disk = int(subprocess.check_output(['du','-sk',target]).split()[0])*1024
    print('Rust clean build %.3fs, isolated per-repo target %d B allocated, binary %d B' % (rt,disk,rust.stat().st_size),flush=True)
    ref=json.loads(run(rust,'stats'))
    assert stats==ref,(stats,ref)
    r=json.loads(run(rust,'compact',*flags))
    assert b['summary']==r['summary'] and b['first_kept_entry_id']==r['first_kept_entry_id']
    assert json.loads(run(rust,'recall',*regex))['total']==12
    for exe,name in [(cl,'Clack'),(rust,'Rust')]:
        times=[]
        for _ in range(15):
            t=time.perf_counter(); run(exe,'compact',*flags); times.append(1000*(time.perf_counter()-t))
        print('%s compact median %.3f ms (15 runs, %d B JSONL)' % (name,statistics.median(times),f.stat().st_size))
PY
