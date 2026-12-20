"""Independent fixed display-grid stimulus; legacy actual-first mode unchanged.

Same368/40ms/25ms hold, fresh guards, min spacing, windows and all numeric
acceptance limits. Late first AX response never shifts every later target.
"""
import transport_analysis as previous

def assess_trial(row,cpu):
 out=previous.assess_trial(row,cpu)
 s=row['sender'];posts=s['downSequenceUptime'];ups=s['upSequenceUptime'];waits=s['waitTiming']
 assert s.get('actualAnchorEnabled') is False and s.get('phaseGridRequested') is True
 assert s.get('explicitKeyHold') is True and s.get('keyHoldMinimumSeconds')==.025
 expected=[cpu['plan']['firstDown']]+[max(cpu['plan']['firstDown']+i*.04,posts[i-1]+.03) for i in range(1,368)]
 scheduled=s.get('scheduledDownUptime',[])
 good=len(scheduled)==len(waits)==368 and all(abs(a-z)<1e-8 for a,z in zip(scheduled,expected))
 good=good and all(abs(a-w['target'])<1e-8 for a,w in zip(scheduled,waits))
 good=good and all(u-p>=.025-.00005 for p,u in zip(posts,ups)) and all(u<p for u,p in zip(ups,posts[1:]))
 edges=[e for e in s['edgeTiming'] if not e['down'] and not e['modifier']]
 good=good and len(edges)==368 and all(e['guardBegan']>=p+.025-.00005 for p,e in zip(posts,edges))
 out['pacedInputEvidence']=dict(matched=good,keys=368,scope='fixed display-aligned original grid; late first post never shifts later targets; same25ms minimum hold and min30ms spacing; fresh edge guards, unchanged numeric acceptance limits')
 out['stimulusCadence']='display-grid'
 out['timingEvidenceMatched']=out['timingEvidenceMatched'] and good
 return out
