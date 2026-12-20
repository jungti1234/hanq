"""Fixed synthetic cadence/CPU comparison. Never reads actual user text."""
import math,statistics

def p95(v):return sorted(v)[math.ceil(len(v)*.95)-1]
def contrast(values):
    assert len(values)==6
    mean=statistics.mean(values);se=statistics.stdev(values)/math.sqrt(6)
    # One-sided95%, df5; NIST Student-t critical table (rounded up).
    return dict(mean=mean,lower95=mean-2.016*se,upper95=mean+2.016*se,values=values,assumption='paired t interval, six contrasts; same-host descriptive inference, not universal correctness')

def timing_evidence(sender):
    """Validate actual timestamps; never replace them with planned deadlines."""
    edges=sender.get('edgeTiming',[]);waits=sender.get('waitTiming',[])
    downs=[e for e in edges if e['down'] and not e['modifier']]
    ups=[e for e in edges if not e['down'] and not e['modifier']]
    matched=len(waits)==len(downs)==len(ups) and len(downs) in [368,1472] and len(edges)<=9000
    matched=matched and all(all(math.isfinite(e[k]) for k in ['guardBegan','guardEnded','preparedAt','postedAt']) and e['guardBegan']<=e['guardEnded']<=e['preparedAt']<=e['postedAt'] for e in edges)
    matched=matched and all(w['began']<=w['ended'] and w['ended']>=w['target']-.00005 and w['ended']<=e['guardBegan'] for w,e in zip(waits,downs))
    matched=matched and all(abs(e['postedAt']-p)<1e-8 for e,p in zip(downs,sender['downSequenceUptime'])) and all(abs(e['postedAt']-p)<1e-8 for e,p in zip(ups,sender['upSequenceUptime']))
    return dict(matched=matched,wakeErrorMs=[(w['ended']-w['target'])*1000 for w in waits],guardMs=[(e['guardEnded']-e['guardBegan'])*1000 for e in edges],downGuardMs=[(e['guardEnded']-e['guardBegan'])*1000 for e in downs],afterWaitToPostMs=[(e['postedAt']-w['ended'])*1000 for w,e in zip(waits,downs)],senderCPUSeconds=sender.get('senderCPUSeconds'))

def cadence_pair(a,z):
    dif=[abs(x-y) for x,y in zip(a['phaseMs'],z['phaseMs'])]
    assert len(dif)==368 and len(a['holdsMs'])==len(z['holdsMs'])==368
    return dict(meanGapDifferenceMs=z['meanGapMs']-a['meanGapMs'],phaseMeanAbsoluteDifferenceMs=statistics.mean(dif),phaseP95AbsoluteDifferenceMs=p95(dif),phaseMaximumDifferenceMs=max(dif),passed=abs(z['meanGapMs']-a['meanGapMs'])<=.03 and statistics.mean(dif)<=1 and p95(dif)<=2 and max(dif)<=12 and abs(p95(z['holdsMs'])-p95(a['holdsMs']))<=2)

def assess_trial(row,cpu):
    sender=row['sender'];plan=cpu['plan'];n=plan['keyCount'];gap=plan['gap'];assert n in [368,1472] and gap in [.02,.04] and (n==368 or gap==.04);inputSeconds=64 if n==1472 else (8.5 if gap==.02 else 16)
    posts=sender['downSequenceUptime'];ups=sender['upSequenceUptime'];planned=sender['plannedDownUptime'];received=row['receiverOriginalReceiptTimes'];handled=row['receiverOriginalHandledTimes']
    assert len(posts)==len(ups)==len(planned)==len(received)==len(handled)==n
    stages=row['receiverStages'];assert stages.get('captureMode')==1 and stages.get('axMeasured') is False and not stages.get('windowClipped',True) and not stages.get('clipped',True)
    windows=sorted([v for v in stages['intervals'] if v['kind']==1],key=lambda x:x['ordinal'])
    assert [v['ordinal'] for v in windows]==list(range(1,n+1))
    assert all(p-.0001<=w['began']<=v+.0001<=h+.0002<=w['ended']+.0003 for p,w,v,h in zip(posts,windows,received,handled))
    phase=[(p-t)*1000 for p,t in zip(posts,planned)];gaps=[(z-a)*1000 for a,z in zip(posts,posts[1:])];holds=[(u-p)*1000 for p,u in zip(posts,ups)]
    fixed=all(abs(t-plan['firstDown']-i*gap)<1e-7 for i,t in enumerate(planned))
    bounds=[(cpu['idleStart'],plan['idleStart']),(cpu['inputStart'],plan['inputStart']),(cpu['end'],plan['end'])]
    timing=all(abs(v['time']-t)<=.002 and 0<=v['readEnded']-v['readBegan']<=.001 for v,t in bounds)
    durations=[cpu['inputStart']['time']-cpu['idleStart']['time'],cpu['end']['time']-cpu['inputStart']['time']]
    complete=cpu['inputStart']['time']<=posts[0]<=handled[-1]<cpu['end']['time']
    evidence={}
    for name,start,end in [('idle',cpu['idleStart'],cpu['inputStart']),('input',cpu['inputStart'],cpu['end'])]:
        duration=end['time']-start['time'];used=end['cpuSeconds']-start['cpuSeconds'];assert duration>0 and used>=0
        evidence[name]=dict(seconds=duration,cpuSeconds=used,cpuPercent=used/duration*100,**{k+'Delta':end[k]-start[k] for k in ['readBytes','writtenBytes','logicalWrites','wakeups']})
    health=all(row[k]['allExpectedTapsActive'] for k in ['productMonitoringBefore','productMonitoringAfter'])
    metrics={k:[(z-a)*1000 for a,z in zip(posts,v)] for k,v in [('postToWindowMs',[w['began'] for w in windows]),('postToViewMs',received),('postToHandledMs',handled)]}
    good=bool(row['passed'] and row['wholeUTF16Exact'] and row['selectionMatched'] and row['sourceMatched'] and row['originalKeyDowns']==n and row['repairKeyDowns']==0 and sender['postedDowns']==sender['postedUps']==n and sender['controlledCadence'] and not row['receiverTimingClipped'] and health)
    cadence=fixed and abs(statistics.mean(gaps)-gap*1000)<=.03 and min(gaps)>=gap*750-.2 and min(phase)>=-.05 and max(phase)<=12
    timingDetail=timing_evidence(sender)
    return dict(plannedInputSeconds=inputSeconds,inputMatched=good,clockMatched=timing and abs(durations[0]-5)<=.004 and abs(durations[1]-inputSeconds)<=.004 and complete and cpu['sameProcess'],timingEvidenceMatched=timingDetail['matched'],timingDetail=timingDetail,cadenceMatched=cadence,phaseMs=phase,holdsMs=holds,gapsMs=gaps,meanGapMs=statistics.mean(gaps),p95GapMs=p95(gaps),p95PhaseMs=p95(phase),metrics=metrics,verificationMs=row['confirmAfterLastPostMs']+(sender['finishedUptime']-posts[-1])*1000,**evidence)

def assess_all(rows):
    assert len(rows)==24
    durations={r['plannedInputSeconds'] for r in rows};assert len(durations)==1;inputSeconds=durations.pop();assert inputSeconds in [8.5,16]
    comparisons=[];latency=[]
    def get(build,cross,repeat,on):
        v=[r for r in rows if r['build']==build and r['cross']==cross and r['repeat']==repeat and r['on']==on];assert len(v)==1;return v[0]
    pairDeltas=[];crosses=[]
    for cross in ['forward','reverse']:
        deltas=[]
        for repeat in range(3):
            before={on:get(270,cross,repeat,on) for on in [False,True]};after={on:get(274,cross,repeat,on) for on in [False,True]}
            for on in [False,True]:
                comparisons.append(dict(cross=cross,repeat=repeat,on=on,**cadence_pair(before[on],after[on])))
            delta=(after[True]['input']['cpuSeconds']-after[False]['input']['cpuSeconds'])-(before[True]['input']['cpuSeconds']-before[False]['input']['cpuSeconds']);pairDeltas.append(delta);deltas.append(delta)
        crosses.append(dict(cross=cross,extraDiagnosticCPUSeconds=statistics.mean(deltas),extraDiagnosticPP=statistics.mean(deltas)/inputSeconds*100))
    groups=[]
    for build in [270,274]:
        for on in [False,True]:
            group=[r for r in rows if r['build']==build and r['on']==on];assert len(group)==6
            groups.append(dict(build=build,on=on,trials=6,inputCPU=statistics.mean(r['input']['cpuPercent'] for r in group),inputCPUSeconds=statistics.mean(r['input']['cpuSeconds'] for r in group),idleCPU=statistics.mean(r['idle']['cpuPercent'] for r in group),idleCPUSeconds=statistics.mean(r['idle']['cpuSeconds'] for r in group)))
    def group(build,on):return next(r for r in groups if r['build']==build and r['on']==on)
    for on in [False,True]:
        a=[r for r in rows if r['build']==270 and r['on']==on];z=[r for r in rows if r['build']==274 and r['on']==on]
        for metric in a[0]['metrics']:
            av=[v for r in a for v in r['metrics'][metric]];zv=[v for r in z for v in r['metrics'][metric]]
            latency.append(dict(on=on,metric=metric,beforeP95=p95(av),afterP95=p95(zv),beforeMax=max(av),afterMax=max(zv),passed=p95(zv)<=p95(av)+5 and max(zv)<=max(30,max(av)+10)))
    ci=contrast(pairDeltas);ci['upperPP']=ci['upper95']/inputSeconds*100;ci['meanPP']=ci['mean']/inputSeconds*100
    checks=dict(exactInput=all(r['inputMatched'] for r in rows),fixedWindows=all(r['clockMatched'] for r in rows),cadenceAll=all(r['cadenceMatched'] for r in rows),cadencePairs=all(c['passed'] for c in comparisons),noOrdinaryCaptures=all(r['captureFiles']==0 for r in rows),noOrdinaryPhysicalWrites=all(r[k]['writtenBytesDelta']==0 for r in rows for k in ['idle','input']),extraDiagnosticCPUUpper95Within05PP=ci['upper95']<=inputSeconds*.005,bothCrossesWithin05PP=all(c['extraDiagnosticPP']<=.5 for c in crosses),absoluteInputCPUWithin1PP=all(group(274,on)['inputCPU']<=group(270,on)['inputCPU']+1 for on in [False,True]),absoluteCPUTimeWithin1PPWindow=all(group(274,on)['inputCPUSeconds']<=group(270,on)['inputCPUSeconds']+inputSeconds*.01 for on in [False,True]),idleWithin03PP=all(group(274,on)['idleCPU']<=group(270,on)['idleCPU']+.3 for on in [False,True]),latency=all(v['passed'] for v in latency),candidateVerificationWithin50ms=all(r['verificationMs']<=50 for r in rows if r['build']==274))
    checks['timingEvidence']=all(r.get('timingEvidenceMatched',False) for r in rows)
    return dict(passed=all(checks.values()),checks=checks,groups=groups,diagnosticContrast=ci,crosses=crosses,cadencePairs=comparisons,latency=latency,scope='predeclared same368 keys/matched20or40ms absolute cadence;5s idle/fixed8.5or16s CPU windows; core-one HanQ process only; noninferiority margin0.5pp, six paired contrasts; no universal safety or physical-key claim')
