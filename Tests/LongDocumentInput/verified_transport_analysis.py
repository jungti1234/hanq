"""New independent12-contrast/48-trial protocol; older outcomes unchanged.

Final latency is a directly observed full-result match after receiver handling,
not sender JSON completion minus an assumed dwell/serialization duration.
"""
import math,statistics
import paced_transport_analysis as previous
import modifier_preparation_analysis as modifiers
import cpu_bounds as bounds


def upper95(intervals):
    n=len(intervals);assert n==12
    assert all(bounds.finite(p['lower']) and bounds.finite(p['upper']) and p['lower']<=p['upper'] for p in intervals)
    centers=[(p['lower']+p['upper'])/2 for p in intervals]
    radii=[(p['upper']-p['lower'])/2 for p in intervals]
    # NIST one-sided95%, df11, rounded upward1.796; same deterministic
    # measurement-error allowance as the previous six-contrast protocol.
    nominal=statistics.mean(centers)+1.796*statistics.stdev(centers)/math.sqrt(n)
    allowance=statistics.mean(radii)+1.796*math.sqrt(sum(x*x for x in radii)/(n-1))/math.sqrt(n)
    return dict(centerMean=statistics.mean(centers),nominalUpper95=nominal,measurementAllowance=allowance,
        conservativeUpper95=nominal+allowance,noInterpolation=True,n=n,tCritical=1.796,
        statisticalAssumption='twelve paired t approximation, same host only; error allowance deterministic; not universal regression-free proof')


def assess_trial(row,cpu,warmup,pacing='actual-first'):
    assert pacing in ['actual-first','display-grid','frame-grid','frame-grid-end','frame-grid-actual-end']
    if pacing in ['frame-grid','frame-grid-end','frame-grid-actual-end']:
        import frame_grid_analysis
        out=frame_grid_analysis.assess_trial(row,cpu,end_anchored=pacing!='frame-grid',actual_end=pacing=='frame-grid-actual-end')
    elif pacing=='display-grid':
        import phase_grid_analysis
        out=phase_grid_analysis.assess_trial(row,cpu)
    else:
        out=previous.assess_trial(row,cpu)
    out["modifierPreparationEvidence"]=modifiers.evidence(row["sender"])
    out["timingEvidenceMatched"]=out["timingEvidenceMatched"] and out["modifierPreparationEvidence"]["matched"]
    proof=row.get('receiverFinalProof',{});s=row['sender'];last=s['downSequenceUptime'][-1]
    first=proof.get('firstMatchUptime',float('nan'))
    good=proof.get('enabled') is True and proof.get('verified') is True and proof.get('clockValid') is True
    good=good and bounds.finite(first) and row['receiverOriginalHandledTimes'][-1]<=first<=last+out['verificationMs']/1000+.001
    good=good and isinstance(proof.get('observations'),int) and 2<=proof['observations']<=512 and isinstance(proof.get('invalidations'),int) and 0<=proof['invalidations']<=512
    good=good and bounds.finite(proof.get('lastObservationUptime')) and proof['lastObservationUptime']>=first
    warm=warmup.get('completed') is True and warmup.get('keysPosted')==0 and warmup.get('seconds')==12 and warmup.get('observedOriginalDowns')==warmup.get('observedRepairDowns')==0
    warm=warm and all(bounds.finite(warmup.get(k)) for k in ['beganUptime','endedUptime'])
    warm=warm and warmup['endedUptime']-warmup['beganUptime']>=11.999 and warmup['endedUptime']<=cpu['plan']['idleStart']-.9
    out['toolVerificationMs']=out['verificationMs']
    out['directFinalProofMatched']=good
    out['settlingMatched']=warm
    out['timingEvidenceMatched']=out['timingEvidenceMatched'] and good and warm
    out['verificationMs']=(first-last)*1000 if good else None
    out['verificationScope']='direct owned AppKit fullUTF16/caret/source match after last original handler, subsequently revalidated; original stable full verification mandatory; sender dwell/JSON polling excluded by observation, never subtraction'
    return out


def pair(a,z):return previous.pair(a,z)


def assess_all(rows,candidate_build=274,baseline_build=270):
    assert type(baseline_build) is int and baseline_build>0
    assert type(candidate_build) is int and candidate_build>0 and candidate_build!=baseline_build
    assert len(rows)==48 and len({r['name'] for r in rows})==48
    assert not any(r.get('externalProfiler',False) for r in rows),'external profiling excluded from ordinary CPU acceptance'
    durations={r['plannedInputSeconds'] for r in rows};assert len(durations)==1
    inputSeconds=durations.pop();assert inputSeconds in [16,64]
    keys=368 if inputSeconds==16 else 1472
    assert all(len(r['gapsMs'])==keys-1 for r in rows)
    def get(build,cross,repeat,on):
        v=[r for r in rows if (r['build'],r['cross'],r['repeat'],r['on'])==(build,cross,repeat,on)]
        assert len(v)==1;return v[0]
    comparisons=[];intervals=[];crosses=[]
    for cross in ['forward','reverse']:
        local=[]
        for repeat in range(6):
            a={on:get(baseline_build,cross,repeat,on) for on in [False,True]};z={on:get(candidate_build,cross,repeat,on) for on in [False,True]}
            for on in [False,True]:comparisons.append(dict(cross=cross,repeat=repeat,on=on,**pair(a[on],z[on])))
            value=bounds.diagnostic_contrast(a[False]['cpuBounds']['input'],a[True]['cpuBounds']['input'],z[False]['cpuBounds']['input'],z[True]['cpuBounds']['input'])
            intervals.append(value);local.append(value)
        crosses.append(dict(cross=cross,lowerCPUSeconds=statistics.mean(p['lower'] for p in local),upperCPUSeconds=statistics.mean(p['upper'] for p in local),upperPP=statistics.mean(p['upper'] for p in local)/inputSeconds*100))
    ci=upper95(intervals);ci.update(intervals=intervals,upperPP=ci['conservativeUpper95']/inputSeconds*100,centerPP=ci['centerMean']/inputSeconds*100)
    groups=[];latency=[]
    for build in [baseline_build,candidate_build]:
        for on in [False,True]:
            local=[r for r in rows if r['build']==build and r['on']==on];assert len(local)==12
            group=dict(build=build,on=on,trials=12,inputCPU=statistics.mean(r['input']['cpuPercent'] for r in local),inputCPUSeconds=statistics.mean(r['input']['cpuSeconds'] for r in local),idleCPU=statistics.mean(r['idle']['cpuPercent'] for r in local),idleCPUSeconds=statistics.mean(r['idle']['cpuSeconds'] for r in local))
            for period in ['idle','input']:
                for key in ['lower','upper','percentLower','percentUpper']:group[period+key[0].upper()+key[1:]]=statistics.mean(r['cpuBounds'][period][key] for r in local)
            group["inputCPUSecondsPer368Keys"]=group["inputCPUSeconds"]*368/keys
            group["inputLowerPer368Keys"]=group["inputLower"]*368/keys
            group["inputUpperPer368Keys"]=group["inputUpper"]*368/keys
            groups.append(group)
    def group(build,on):return next(g for g in groups if g['build']==build and g['on']==on)
    for on in [False,True]:
        a=[r for r in rows if r['build']==baseline_build and r['on']==on];z=[r for r in rows if r['build']==candidate_build and r['on']==on]
        assert all(set(r['metrics'])==set(a[0]['metrics']) for r in a+z)
        for name in a[0]['metrics']:
            av=[v for r in a for v in r['metrics'][name]];zv=[v for r in z for v in r['metrics'][name]]
            latency.append(dict(on=on,metric=name,beforeP95=bounds.percentile(av,.95),afterP95=bounds.percentile(zv,.95),beforeMax=max(av),afterMax=max(zv),passed=bounds.percentile(zv,.95)<=bounds.percentile(av,.95)+5 and max(zv)<=max(30,max(av)+10)))
    checks=dict(exactInput=all(r['inputMatched'] for r in rows),fixedWindows=all(r['clockMatched'] for r in rows),
        cadenceAll=all(r['cadenceMatched'] for r in rows),cadencePairs=all(p['passed'] for p in comparisons),
        noOrdinaryCaptures=all(r['captureFiles']==0 for r in rows),noOrdinaryPhysicalWrites=all(r[p]['writtenBytesDelta']==0 for r in rows for p in ['idle','input']),
        extraDiagnosticCPUUpper95Within05PP=ci['conservativeUpper95']<=inputSeconds*.005,bothCrossesWithin05PP=all(c['upperPP']<=.5 for c in crosses),
        absoluteInputCPUWithin1PP=all(group(candidate_build,on)['inputPercentUpper']<=group(baseline_build,on)['inputPercentLower']+1 for on in [False,True]),
        absoluteCPUTimeWithin1PPWindow=all(group(candidate_build,on)['inputUpper']<=group(baseline_build,on)['inputLower']+inputSeconds*.01 for on in [False,True]),
        idleWithin03PP=all(group(candidate_build,on)['idlePercentUpper']<=group(baseline_build,on)['idlePercentLower']+.3 for on in [False,True]),
        latency=all(p['passed'] for p in latency),candidateVerificationWithin50ms=all(bounds.finite(r['verificationMs']) and r['verificationMs']<=50 for r in rows if r['build']==candidate_build),
        timingEvidence=all(r['timingEvidenceMatched'] for r in rows),directFinalProof=all(r['directFinalProofMatched'] for r in rows),settling=all(r['settlingMatched'] for r in rows),
        tapSnapshotsAvailable=all(r['tapSnapshots']['available'] for r in rows),pacedInputEvidence=all(r['pacedInputEvidence']['matched'] for r in rows))
    return dict(passed=all(checks.values()),checks=checks,groups=groups,boundedGroups=groups,diagnosticContrast=ci,crosses=crosses,cadencePairs=comparisons,latency=latency,
        scope=f'independent verified-transport-v1,48trials/12contrasts; same{keys}keys/40ms/{inputSeconds}s input/25ms hold/12s settling; actual rate/distribution margins unchanged; direct full-result proof50ms; original endpoint/body/caret/source/6taps still mandatory; HanQ internal per-key duration unmeasured; old failures not pooled or rewritten')
