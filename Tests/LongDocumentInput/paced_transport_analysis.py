"""Actual-first-down cadence and explicit25ms minimum hold, both builds alike.

Changes the common synthetic stimulus, not the product or acceptance margins.
All final key-edge guards remain fresh after every wait.
"""
import transport_analysis as previous


def assess_trial(row, cpu):
    out=previous.assess_trial(row,cpu)
    s=row['sender'];posts=s['downSequenceUptime'];ups=s['upSequenceUptime'];waits=s['waitTiming']
    assert s.get('actualAnchorEnabled') is True and s.get('explicitKeyHold') is True
    assert s.get('keyHoldMinimumSeconds')==.025
    scheduled=s.get('scheduledDownUptime',[])
    expected=[cpu['plan']['firstDown']]+[max(posts[0]+i*.04,posts[i-1]+.03) for i in range(1,368)]
    good=len(scheduled)==len(waits)==368 and all(abs(a-z)<1e-8 for a,z in zip(scheduled,expected))
    good=good and all(abs(a-w['target'])<1e-8 for a,w in zip(scheduled,waits))
    good=good and all(u-p>=.025-.00005 for p,u in zip(posts,ups)) and all(u<p for u,p in zip(ups,posts[1:]))
    up_edges=[e for e in s['edgeTiming'] if not e['down'] and not e['modifier']]
    good=good and all(e['guardBegan']>=p+.025-.00005 for p,e in zip(posts,up_edges))
    before=sum(e['guardBegan']<h for e,h in zip(up_edges,row['receiverOriginalHandledTimes']))
    out['pacedInputEvidence']=dict(matched=good,keys=368,upGuardBeforeReceiverHandled=before,
        scope='first actual down anchors subsequent wait targets; actual25ms minimum hold before fresh up guard; original request grid retained descriptively; no cached safety result')
    out['timingEvidenceMatched']=out['timingEvidenceMatched'] and good
    return out


def pair(a,z):return previous.pair(a,z)


def assess_all(rows):
    out=previous.assess_all(rows)
    out['checks']['pacedInputEvidence']=all(r['pacedInputEvidence']['matched'] for r in rows)
    out['passed']=all(out['checks'].values())
    out['scope']='paced-transport-v1; same actual-first-down schedule/25ms minimum hold on exact270/274; same368keys/40ms/5s idle/16s input; unchanged actual-rate, distribution, CPU/latency/I/O/adoption margins; earlier failed observer modes not pooled; HanQ internal all-key callback duration unmeasured'
    return out
