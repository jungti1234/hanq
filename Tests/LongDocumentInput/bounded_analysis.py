"""Independent matched-rate protocol. Legacy failures remain legacy failures."""
import math, statistics
import cadence_analysis as legacy
import cpu_bounds as bounds


def pair(a, z):
    return bounds.pair(a['rate'], z['rate'], a['holdsMs'], z['holdsMs'])


def prefetch_evidence(sender):
    if not sender.get('prefetchEnabled',False):
        return dict(enabled=False,matched=not sender.get('prefetchTiming',[]),calls=0,cpuSeconds=0)
    rows=sender.get('prefetchTiming',[])
    assert sender.get('prefetchBudgetSeconds')==.010 and sender.get('prefetchLimit')==256
    downs=[e for e in sender['edgeTiming'] if e['down'] and not e['modifier']]
    waits=sender['waitTiming']
    good=len(rows)==len(downs)==len(waits)==368
    good=good and all(all(bounds.finite(r[k]) for k in ['target','began','queryEnded','readyAt','cpuSeconds']) and
                      isinstance(r['calls'],int) and 1<=r['calls']<=256 and r['cpuSeconds']>=0 and
                      r['target']-.010-.00005<=r['began']<=r['queryEnded']<=r['readyAt'] and
                      r['readyAt']>=r['target']-.00005 for r in rows)
    good=good and all(abs(r['target']-w['target'])<1e-8 and abs(r['queryEnded']-w['began'])<1e-8 and
                      abs(r['readyAt']-w['ended'])<1e-8 and r['readyAt']<=e['guardBegan'] for r,w,e in zip(rows,waits,downs))
    used=sum(r['cpuSeconds'] for r in rows)
    good=good and used<=sender['senderCPUSeconds']+.001
    return dict(enabled=True,matched=good,calls=sum(r['calls'] for r in rows),cpuSeconds=used,
                scope='extra fresh read queries only; answers never permit posting; final original full guard still fresh; readiness lag includes prefetch overrun, not only timer error')


def resource_window(points, start, end):
    result = bounds.window(points, start, end)
    a, z = result['start'], result['end']
    for name in ['readBytes', 'writtenBytes', 'logicalWrites', 'wakeups']:
        assert all(isinstance(p[name], int) and p[name] >= 0 for p in points)
        ordered = sorted(points, key=lambda p: p['readBegan'])
        assert all(p[name] <= q[name] for p, q in zip(ordered, ordered[1:]))
        result[name + 'Lower'] = max(0, z['before'][name] - a['after'][name])
        result[name + 'Upper'] = z['after'][name] - a['before'][name]
    return result


def assess_trial(row, cpu):
    assert cpu.get('method') == 'bounded-counter-v1'
    assert not row['sender'].get('guardProfile',{}).get('enabled',False), 'separate guard profiling excluded from ordinary CPU comparison'
    assert not row.get('receiverWork',{}).get('enabled',False), 'separate receiver work profiling excluded from ordinary CPU comparison'
    # Original exact-body/caret/source/count/taps, receiver timing and complete
    # timestamp-chain checks remain in the original analyzer without edits.
    out = legacy.assess_trial(row, cpu)
    out['prefetch'] = prefetch_evidence(row['sender'])
    out['timingEvidenceMatched'] = out['timingEvidenceMatched'] and out['prefetch']['matched']
    plan = cpu['plan']
    assert plan['gap'] == .04 and plan['keyCount'] in [368,1472]
    assert abs(plan['inputStart'] - plan['idleStart'] - 5) < 1e-7
    assert abs(plan['end'] - plan['inputStart'] - out['plannedInputSeconds']) < 1e-7
    assert abs(plan['firstDown'] - plan['inputStart'] - .5) < 1e-7
    assert cpu['sourceChanges'] == 0 and cpu['sameProcess']
    points = cpu['samples']
    assert 6 <= len(points) <= 2000
    reads_matched = all(0 <= p['readEnded'] - p['readBegan'] <= .001 for p in points)
    out['legacyClockMatched'] = out['clockMatched']
    out['legacyCadenceMatched'] = out['cadenceMatched']
    out['rate'] = bounds.cadence(row['sender']['downSequenceUptime'], row['sender']['plannedDownUptime'])
    out['cadenceMatched'] = out['rate']['rateMatched']
    complete = plan['inputStart'] <= row['sender']['downSequenceUptime'][0] <= row['receiverOriginalHandledTimes'][-1] < plan['end']
    # Preserve this protocol's <=1ms gate, but keep complete input/timing
    # evidence in the report when a read is slow. No retry or relaxed pass.
    out['readDurationWithin1ms'] = reads_matched
    out['maximumReadDurationMs'] = max((p['readEnded']-p['readBegan'])*1000 for p in points)
    out['clockMatched'] = complete and reads_matched
    out['cpuBounds'] = {}
    for name, start, end in [('idle', plan['idleStart'], plan['inputStart']), ('input', plan['inputStart'], plan['end'])]:
        value = resource_window(points, start, end)
        out['cpuBounds'][name] = value
        # Center is only a descriptive interval center, never a reconstructed
        # CPU value. Acceptance below always uses conservative interval ends.
        out[name] = dict(seconds=end-start, cpuSeconds=(value['lower']+value['upper'])/2,
                         cpuPercent=(value['percentLower']+value['percentUpper'])/2,
                         **{k+'Delta': value[k+'Upper'] for k in ['readBytes', 'writtenBytes', 'logicalWrites', 'wakeups']})
    return out


def assess_all(rows):
    assert len(rows) == 24
    assert all(r['plannedInputSeconds'] == 16 for r in rows)
    # Reuse the existing input, latency, captures, I/O and final-result checks.
    out = legacy.assess_all(rows)
    out['legacyDescriptiveContrast'] = out.pop('diagnosticContrast')

    def get(build, cross, repeat, on):
        values = [r for r in rows if (r['build'], r['cross'], r['repeat'], r['on']) == (build, cross, repeat, on)]
        assert len(values) == 1
        return values[0]

    contrasts, comparisons, crosses = [], [], []
    for cross in ['forward', 'reverse']:
        local = []
        for repeat in range(3):
            a = {on: get(270, cross, repeat, on) for on in [False, True]}
            z = {on: get(274, cross, repeat, on) for on in [False, True]}
            for on in [False, True]:
                comparisons.append(dict(cross=cross, repeat=repeat, on=on, **pair(a[on], z[on])))
            value = bounds.diagnostic_contrast(a[False]['cpuBounds']['input'], a[True]['cpuBounds']['input'],
                                              z[False]['cpuBounds']['input'], z[True]['cpuBounds']['input'])
            contrasts.append(value)
            local.append(value)
        crosses.append(dict(cross=cross, lowerCPUSeconds=statistics.mean(p['lower'] for p in local),
                            upperCPUSeconds=statistics.mean(p['upper'] for p in local),
                            upperPP=statistics.mean(p['upper'] for p in local)/16*100))
    ci = bounds.upper95(contrasts)
    ci['intervals'] = contrasts
    ci['upperPP'] = ci['conservativeUpper95']/16*100
    ci['centerPP'] = ci['centerMean']/16*100
    groups = []
    for build in [270, 274]:
        for on in [False, True]:
            group = [r for r in rows if r['build'] == build and r['on'] == on]
            assert len(group) == 6
            value = dict(build=build, on=on, trials=6)
            for period in ['idle', 'input']:
                for key in ['lower', 'upper', 'percentLower', 'percentUpper']:
                    value[period+key[0].upper()+key[1:]] = statistics.mean(r['cpuBounds'][period][key] for r in group)
            groups.append(value)

    def group(build, on):
        return next(g for g in groups if g['build'] == build and g['on'] == on)

    checks = out['checks']
    checks.update(cadencePairs=all(p['passed'] for p in comparisons),
                  extraDiagnosticCPUUpper95Within05PP=ci['conservativeUpper95'] <= .08,
                  bothCrossesWithin05PP=all(p['upperPP'] <= .5 for p in crosses),
                  absoluteInputCPUWithin1PP=all(group(274, on)['inputPercentUpper'] <= group(270, on)['inputPercentLower']+1 for on in [False, True]),
                  absoluteCPUTimeWithin1PPWindow=all(group(274, on)['inputUpper'] <= group(270, on)['inputLower']+.16 for on in [False, True]),
                  idleWithin03PP=all(group(274, on)['idlePercentUpper'] <= group(270, on)['idlePercentLower']+.3 for on in [False, True]))
    out.update(passed=all(checks.values()), boundedGroups=groups, diagnosticContrast=ci, crosses=crosses, cadencePairs=comparisons,
               scope='independent bounded-counter-v1; same368 keys/40ms slots and matched distributions/aligned key phases; fixed5s idle/16s input; conservative bounds for HanQ process only, core-one; six paired t approximation; old failures unchanged')
    return out
