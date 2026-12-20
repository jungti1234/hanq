"""Validate opt-in early Shift preparation without weakening any final guard."""
import math

def evidence(s):
    if not s.get('modifierPreparationRequested',False):
        return dict(matched=True,requested=False,scope='legacy/default timing unchanged')
    entries=s.get('modifierPreparationTiming',[]);edges=s.get('edgeTiming',[]);waits=s.get('waitTiming',[])
    n=len(s.get('downSequenceUptime',[]));good=n in [368,1472] and s.get('controlledCadence') is True and s.get('modifierPreparationLeadSeconds')==.008 and len(entries)==16*(n//368) and len(edges)==n*2+32*(n//368) and len(waits)==n
    expected={}
    fields=['target','modifierWaitBegan','modifierWaitEnded','keyWaitBegan','keyWaitEnded']
    for v in entries:
        i=v.get('ordinal');valid=type(i) is int and 0<=i<n and i not in expected and all(type(v.get(k)) in [int,float] and math.isfinite(v[k]) for k in fields)
        good=good and valid
        if valid:expected[i]=v
    at=0
    for i in range(n):
        shifted=i in expected;count=4 if shifted else 2;part=edges[at:at+count];at+=count
        shape=[(True,True),(True,False),(False,False),(False,True)] if shifted else [(True,False),(False,False)]
        good=good and len(part)==count and [(e.get('down'),e.get('modifier')) for e in part]==shape
        if shifted and len(part)==4 and len(waits)==n:
            v=expected[i];md,kd,ku,mu=part;w=waits[i]
            good=good and v['modifierWaitBegan']<=v['modifierWaitEnded'] and v['modifierWaitEnded']>=v['target']-.008-.00005
            good=good and v['modifierWaitEnded']<=md['guardBegan']<=md['guardEnded']<=md['preparedAt']<=md['postedAt']<=v['keyWaitBegan']<=v['keyWaitEnded']<=kd['guardBegan']
            good=good and abs(w['target']-v['target'])<1e-8 and abs(w['began']-v['keyWaitBegan'])<1e-8 and abs(w['ended']-v['keyWaitEnded'])<1e-8
            good=good and v['keyWaitEnded']>=v['target']-.00005 and kd['postedAt']<=ku['guardBegan']<=ku['postedAt']<=mu['guardBegan']
    good=good and at==len(edges)
    return dict(matched=good,requested=True,preparedModifiers=len(entries),scope='exact16 Shift pairs per368 letters; all fresh edges; Shift post before letter wait, letter guard after wait; original25ms up guard and distribution criteria still separately required')
