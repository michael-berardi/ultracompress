#!/usr/bin/env bash
# Isolate build artifacts; timings include process startup. Requires Python 3.11+.
# ULTRACOMPRESS_REFERENCE: the program of the last release (required), which the new build is compared with.
set -euo pipefail
[ -x "${ULTRACOMPRESS_REFERENCE:-}" ] || { echo "set ULTRACOMPRESS_REFERENCE to the program of the last release" >&2; exit 1; }
ULTRACOMPRESS_REFERENCE="$(cd "$(dirname "$ULTRACOMPRESS_REFERENCE")" && pwd)/$(basename "$ULTRACOMPRESS_REFERENCE")"
export ULTRACOMPRESS_REFERENCE
cd "$(dirname "$0")/.."
export CLACK="${CLACK:-$HOME/.local/bin/clack}" ULTRACOMPRESS_NO_UPDATE_CHECK=1
python3 - <<'PY'
import base64, json, math, os, statistics, subprocess, tempfile, time
from pathlib import Path

def timed(*args):
    t = time.perf_counter()
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL)
    return time.perf_counter() - t

def local_bytes():
    return sum(p.stat().st_size for p in (Path('clack.lock'), Path('ultracompress')) if p.is_file()) + sum(p.stat().st_size for p in Path('.clack').rglob('*') if p.is_file())

with tempfile.TemporaryDirectory(prefix='uc-parity-') as d:
    root = Path(d)
    reference_bin = Path(os.environ['ULTRACOMPRESS_REFERENCE'])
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
    # Positions found in the lower-cased text have to fit the original (İ is longer in lower case), and spaces that are not ASCII are content.
    spaced=[dict(role='user',content='\u00a0indented\u3000'),dict(role='user',content='İ'*400+' '+'a'*400+' needle tail'),dict(role='user',content='next')]
    def piped(exe,cmd,*args):
        return json.loads(subprocess.check_output([exe,cmd,*args],input=json.dumps(spaced).encode()))
    hit=piped(cl,'recall','--query','needle','--snippet-bytes','128')['hits']
    assert len(hit)==1 and 'needle' in hit[0]['snippet'],hit
    for args in (['recall','--query','needle','--snippet-bytes','128'],['compact','--keep','1']):
        old,new=[json.loads(json.dumps(piped(exe,*args)).replace(v,'VERSION')) for exe,v in ((reference_bin,subprocess.check_output([reference_bin,'version']).decode().split()[1]),(cl,subprocess.check_output([cl,'version']).decode().split()[1]))]
        assert old==new,(args,old,new)
    print('PASS text beyond ASCII, as in the last release',flush=True)
    def stdin(exe,cmd,body,*args):
        data=json.dumps(body,ensure_ascii=False).encode()
        return json.loads(subprocess.check_output([exe,cmd,*args],input=data))
    import tomllib
    version=tomllib.loads(Path('clack.toml').read_text())['package']['version']
    for cmd in ('version','-V','--version'):
        assert subprocess.check_output([cl,cmd]).decode()==f'ultracompress {version}\n'
    adapter=dict(entries=rows[1:],policy='vcc',vision='off',keepUserTurns=1,smartKeepTail=False)
    assert stdin(cl,'compact',adapter)==b
    plan=stdin(cl,'plan',adapter)
    assert plan==dict({k:v for k,v in b.items() if k!='summary'},dry_run=True)
    assert plan==json.loads(run(cl,'plan',*flags))
    assert stdin(cl,'stats',dict(entries=rows))==stats
    assert not stdin(cl,'compact',adapter,'--keep-default')['details']['explicitKeep']
    prior=dict(adapter,newPrompt='New task: write a Python script to plot monthly CSV sales as a histogram')
    decision=stdin(cl,'topic-shift',prior)
    assert decision['should_compress'] and decision['should_compact'] and decision['compacted'] is None
    assert decision==stdin(cl,'auto-compress',prior,'--dry-run')
    assert decision==json.loads(run(cl,'topic-shift','--prompt',prior['newPrompt']))
    auto=stdin(cl,'auto-compress',prior)
    assert auto['decision']==decision['decision'] and auto['compacted']['first_kept_entry_id']==''
    assert auto['compacted']['stats']['kept_messages']==0 and auto['compacted']['summary']
    assert not stdin(cl,'auto-compress',prior,'--prompt','continue')['should_compress']
    assert stdin(cl,'auto-compress',prior,'--min-savings-pct','100')['decision']['reason']=='insufficient_savings'
    assert stdin(cl,'topic-shift',dict(prior,autoCompress=dict(enabled=False)))['decision']['reason']=='disabled'
    assert stdin(cl,'topic-shift',dict(prior,entries=[]))['decision']['reason']=='insufficient_history'
    msgs=[dict(role='user',content='hello'),dict(role='toolResult',toolName='read',content='alpha '*3200)]
    plain=stdin(cl,'transform',dict(messages=msgs))
    assert plain['no_gain']==[dict(message_index=1,block_index=0)] and not plain['ops']
    snap=stdin(cl,'transform',dict(messages=msgs,modelVision=True,imageTokensPerFrame=100))
    assert snap['stats']['snap_ops']==1 and snap['ops'][0]['message_index']==1
    assert base64.b64decode(snap['ops'][0]['frames'][0]['png_base64']).startswith(b'\x89PNG\r\n\x1a\n')
    ranked=[dict(type='session',version=3,id='rank',cwd='/repo')]
    for i,text in enumerate(['alpha '*80+'padding '*800,'beta', 'BETA and alpha', 'alpha','none']):
        ranked.append(dict(type='message',id=str(i),parentId=str(i-1) if i else None,message=dict(role='user',content=text)))
    rf=root/'rank.jsonl'; rf.write_text(''.join(json.dumps(row)+'\n' for row in ranked))
    def rank(exe,*args):
        return json.loads(subprocess.check_output([exe,'recall','--session',rf,'--format','pi','--query','alpha beta',*args]))
    full=rank(cl)
    assert full['total']==4 and full['hits'][0]['entry_id']=='2' and full['hits'][0]['matched_terms']==['alpha','beta']
    assert rank(cl,'--limit','1')['hits']==full['hits'][:1]
    assert rank(cl,'--page','2','--limit','2')['hits']==full['hits'][2:]
    assert stdin(cl,'recall',dict(entries=ranked),'--query','alpha beta')==full
    claude=[dict(type='user',uuid='u',sessionId='claude',message=dict(role='user',content='only alpha')),
            dict(type='assistant',uuid='a',parentUuid='u',message=dict(role='assistant',content='beta alpha'))]
    for fmt in ('auto','claude'):
        hit=stdin(cl,'recall',claude,'--format',fmt,'--query','alpha beta','--limit','1','--raw')['hits'][0]
        assert hit['entry_id']=='a' and hit['raw']==claude[1]
    for payload in [b'{"entries":false}', b'{"entries":[],"smartKeepTail":"false"}', b'not-json']:
        bad=subprocess.run([cl,'plan'],input=payload,capture_output=True)
        assert bad.returncode==2 and bad.stderr and not bad.stdout
    print('PASS stdin compact/plan, topic-shift/auto-compress, transform, BM25 pagination and Claude raw recall',flush=True)
    reference=rank(reference_bin)
    assert reference['total']==full['total']
    for expected,actual in zip(reference['hits'],full['hits']):
        assert actual['entry_id']==expected['entry_id'] and actual['matched_terms']==expected['matched_terms']
        assert math.isclose(actual['score'],expected['score'],rel_tol=1e-12)
    assert stdin(reference_bin,'transform',dict(messages=msgs))==plain
    assert stdin(reference_bin,'topic-shift',prior)['decision']['reason']==decision['decision']['reason']
    ref=json.loads(run(reference_bin,'stats'))
    assert stats==ref,(stats,ref)
    r=json.loads(run(reference_bin,'compact',*flags))
    assert b['summary']==r['summary'] and b['first_kept_entry_id']==r['first_kept_entry_id']
    assert json.loads(run(reference_bin,'recall',*regex))['total']==12
    for exe,name in [(cl,'New'),(reference_bin,'Last release')]:
        times=[]
        for _ in range(15):
            t=time.perf_counter(); run(exe,'compact',*flags); times.append(1000*(time.perf_counter()-t))
        print('%s compact median %.3f ms (15 runs, %d B JSONL)' % (name,statistics.median(times),f.stat().st_size))
PY
