"""Independent frame-rounded stimulus; all existing numeric gates unchanged.

Nominal mean40ms, prescribed whole-cycle steps (~33.3/50ms at60Hz), same368
keys and25ms hold. Old fixed40ms failures remain separate and unmodified.
"""
import math
import transport_analysis as previous


def evidence(sender,plan,end_anchored=False,actual_end=False):
    try:
        finite=lambda x:type(x) in [int,float] and math.isfinite(x)
        period=sender['frameGridPeriod'];posts=sender['downSequenceUptime'];ups=sender['upSequenceUptime'];n=plan['keyCount']
        good=sender.get('frameGridRequested') is True and sender.get('frameGridEnabled') is True
        good=good and sender.get('frameGridEndRequested',False) is end_anchored and sender.get('frameGridEndEnabled',False) is end_anchored
        good=good and (not actual_end or end_anchored) and sender.get('actualEndRequested',False) is actual_end and sender.get('actualEndEnabled',False) is actual_end
        delayed=sender.get('firstDelayInjected32ms',False)
        good=good and type(delayed) is bool and (not delayed or end_anchored)
        good=good and sender.get('actualAnchorEnabled') is False and sender.get('phaseGridRequested') is False
        good=good and sender.get('explicitKeyHold') is True and sender.get('keyHoldMinimumSeconds')==.025
        good=good and finite(period) and .004<=period<=.05 and plan['gap']==.04 and n in [368,1472]
        if not good:return dict(matched=False)
        first=plan['firstDown']
        if end_anchored:
            last=first+(n-1)*.04
            targets=[first]+[last-math.floor((n-1-i)*.04/period+.5)*period for i in range(1,n)]
        else:targets=[first+math.floor(i*.04/period+.5)*period for i in range(n)]
        good=all(finite(x) for x in targets) and all(z-a>=.03-1e-9 for a,z in zip(targets,targets[1:]))
        good=good and abs((targets[-1]-targets[0])/(n-1)-.04)<=.00003
        good=good and (not end_anchored or abs(targets[-1]-targets[0]-(n-1)*.04)<1e-8)
        recorded=sender['framePlannedDownUptime'];scheduled=sender['scheduledDownUptime'];waits=sender['waitTiming']
        good=good and len(recorded)==len(scheduled)==len(waits)==len(posts)==len(ups)==n
        good=good and all(abs(a-z)<1e-8 for a,z in zip(recorded,targets))
        expected=[targets[0]+(.032 if delayed else 0)]+[max(targets[i],posts[i-1]+.03) for i in range(1,n)]
        if actual_end:expected[-1]=max(posts[0]+(n-1)*.04,posts[-2]+.03)
        good=good and all(abs(a-z)<1e-8 for a,z in zip(scheduled,expected))
        good=good and all(abs(a-w['target'])<1e-8 for a,w in zip(scheduled,waits))
        good=good and all(u-p>=.025-.00005 for p,u in zip(posts,ups)) and all(u<p for u,p in zip(ups,posts[1:]))
        edges=[e for e in sender['edgeTiming'] if not e['down'] and not e['modifier']]
        good=good and len(edges)==n and all(e['guardBegan']>=p+.025-.00005 for p,e in zip(posts,edges))
        return dict(matched=bool(good),keys=n,periodSeconds=period,endAnchored=end_anchored,actualStartBoundEndpoint=actual_end,firstDelayInjected32ms=delayed,plannedMeanGapMs=(targets[-1]-targets[0])/(n-1)*1000,
                    scope='fixed intermediate frame grid; final target bound to actual first post only when explicitly enabled; same25ms hold/min30ms/fresh guards and unchanged actual-distribution/CPU/latency gates')
    except (KeyError,TypeError,ValueError,ZeroDivisionError,OverflowError,IndexError):
        return dict(matched=False)


def assess_trial(row,cpu,end_anchored=False,actual_end=False):
    out=previous.assess_trial(row,cpu)
    proof=evidence(row['sender'],cpu['plan'],end_anchored=end_anchored,actual_end=actual_end)
    out['pacedInputEvidence']=proof
    out['stimulusCadence']='frame-grid-actual-end' if actual_end else ('frame-grid-end' if end_anchored else 'frame-grid')
    out['firstDelayInjected32ms']=row['sender'].get('firstDelayInjected32ms',False)
    out['timingEvidenceMatched']=out['timingEvidenceMatched'] and proof['matched']
    return out
