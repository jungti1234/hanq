"""Independent actual-transport comparison; never rewrites older qualifications.

OS/fixture deadline lateness is descriptive. Eligibility uses the actual input
amount, order, rate and interval/hold distributions. CPU is still bounded by
all observed cumulative counters. Product cost/adoption margins are unchanged.
"""
import statistics
import bounded_analysis as previous
import cpu_bounds as bounds


def pair(a, z):
    x, y = a['rate'], z['rate']
    assert len(x['gapsMs']) == len(y['gapsMs']) and len(x['gapsMs']) in [367,1471]
    transport = statistics.mean(abs(p-q) for p, q in zip(sorted(x['gapsMs']), sorted(y['gapsMs'])))
    checks = dict(actualRate=x['rateMatched'] and y['rateMatched'],
                  meanGapWithin003ms=abs(x['meanGapMs']-y['meanGapMs']) <= .03,
                  gapDistributionWithin1ms=transport <= 1,
                  gapP95Within2ms=abs(bounds.percentile(x['gapsMs'], .95)-bounds.percentile(y['gapsMs'], .95)) <= 2,
                  holdP95Within2ms=abs(bounds.percentile(a['holdsMs'], .95)-bounds.percentile(z['holdsMs'], .95)) <= 2)
    aligned = [abs(p-q) for p, q in zip(x['phaseMs'], y['phaseMs'])]
    return dict(passed=all(checks.values()), checks=checks, gapTransportMs=transport,
                descriptivePhaseDifferenceMs=dict(mean=statistics.mean(aligned), p95=bounds.percentile(aligned, .95), maximum=max(aligned)),
                scope=f'same ordered{len(x["gapsMs"])+1}keys; actualmean40±0.03ms/min29.8ms; matched actual gap/hold distributions; planned-slot/phase lateness descriptive only; not identical per-key timestamps or old12ms pass')


def tap_snapshots(row):
    before, after = (row[k] for k in ['productMonitoringBefore', 'productMonitoringAfter'])
    a, z = (v.get('tapLatency', []) for v in [before, after])
    ids = lambda rows: {r['tapID'] for r in rows}
    valid = len(a) == len(z) == 6 and len(ids(a)) == 6 and ids(a) == ids(z)
    valid = valid and all(r['valid'] and r['enabled'] and all(bounds.finite(r[k]) and r[k] >= 0 for k in ['minimumMicros', 'averageMicros', 'maximumMicros']) for r in a+z)
    return dict(available=valid, before=a, after=z,
                scope='OS tap latency snapshots only; not product callback execution duration or individual key latency; external readers may reset min/max; not an adoption substitute')


def assess_trial(row, cpu):
    out = previous.assess_trial(row, cpu)
    assert not row['sender'].get('prefetchEnabled', False), 'extra per-key query prefetch excluded'
    assert not row['sender'].get('guardProfile', {}).get('enabled', False)
    # All acquired counter reads, including slow reads, stay in the interval.
    # Any boundary uncertainty makes the candidate upper cost less favorable.
    plan = cpu['plan']
    posts = row['sender']['downSequenceUptime']
    received, handled = (row[k] for k in ['receiverOriginalReceiptTimes', 'receiverOriginalHandledTimes'])
    assert all(bounds.finite(r) and bounds.finite(h) and r <= h for r, h in zip(received, handled))
    out['previousClockMatched'] = out['clockMatched']
    out['clockMatched'] = bool(cpu['sameProcess'] and plan['inputStart'] <= posts[0] <= handled[-1] < plan['end'])
    out['previousPlannedSlotCadenceMatched'] = out['cadenceMatched']
    rate = out['rate']
    rate['previousPlannedSlotRateMatched'] = rate['rateMatched']
    rate['rateMatched'] = abs(rate['meanGapMs']-40) <= .03 and min(rate['gapsMs']) >= 29.8
    rate['eligibilityScope'] = 'actual post intervals only; original planned-slot/12ms results retained descriptively'
    out['cadenceMatched'] = rate['rateMatched']
    out['metrics']['viewReceiptToHandledMs'] = [(h-r)*1000 for r, h in zip(received, handled)]
    windows = sorted([v for v in row['receiverStages']['intervals'] if v['kind'] == 1], key=lambda x:x['ordinal'])
    out['metrics']['windowReceiptToHandledMs'] = [(h-w['began'])*1000 for w,h in zip(windows,handled)]
    out['tapSnapshots'] = tap_snapshots(row)
    out['internalHanQAllKeyLatencyMeasured'] = False
    out['latencyScope'] = f'all{len(posts)} original keys at owned AppKit window/view, receipt-to-return measured separately from post-to-receipt; not HanQ internal per-key timestamps'
    out['transportMethod'] = 'actual-transport-v2'
    return out


def assess_all(rows):
    assert len(rows) == 24 and all(r.get('transportMethod') == 'actual-transport-v2' for r in rows)
    out = previous.assess_all(rows)
    old_pairs = out['cadencePairs']
    comparisons = []
    for cross in ['forward', 'reverse']:
        for repeat in range(3):
            for on in [False, True]:
                get = lambda build: next(r for r in rows if (r['build'],r['cross'],r['repeat'],r['on']) == (build,cross,repeat,on))
                comparisons.append(dict(cross=cross,repeat=repeat,on=on,**pair(get(270),get(274))))
    out['previousDescriptiveCadencePairs'] = old_pairs
    out['cadencePairs'] = comparisons
    out['checks']['cadencePairs'] = all(c['passed'] for c in comparisons)
    out['checks']['tapSnapshotsAvailable'] = all(r['tapSnapshots']['available'] for r in rows)
    out['passed'] = all(out['checks'].values())
    out['scope'] = 'actual-transport-v2; original exact270/274 CPU only, conservative cumulative-counter bounds; actual368keys/40ms rate and gap/hold distributions matched, planned slots and phases descriptive only; owned AppKit all-key latency, OS tap snapshots descriptive; HanQ internal all-key duration unmeasured; unchanged cost/input/latency/I/O/recovery adoption margins; old failures unchanged'
    return out
