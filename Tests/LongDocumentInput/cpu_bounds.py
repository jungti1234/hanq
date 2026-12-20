"""Proposed independent method only; no OS access, input, or old pass rewrite.

Bracket cumulative counters around a requested instant. No interpolation:
before.readEnded <= instant <= after.readBegan. A monotone cumulative counter
at the instant is bounded by the two observed values, regardless of scheduling.
"""
import math, statistics

def finite(value):
    return isinstance(value,(int,float)) and math.isfinite(value)

def bracket(points,instant):
    assert finite(instant)
    ordered=sorted(points,key=lambda p:p['readBegan'])
    assert ordered
    for p in ordered:
        assert all(finite(p[k]) for k in ['readBegan','readEnded','cpuSeconds'])
        assert p['readBegan']<=p['readEnded'] and p['cpuSeconds']>=0
    assert all(a['readEnded']<=z['readBegan'] and a['cpuSeconds']<=z['cpuSeconds'] for a,z in zip(ordered,ordered[1:]))
    before=[p for p in ordered if p['readEnded']<=instant]
    after=[p for p in ordered if p['readBegan']>=instant]
    assert before and after,'unbracketed instant'
    a,z=before[-1],after[0]
    return dict(lower=a['cpuSeconds'],upper=z['cpuSeconds'],before=a,after=z,
                secondsWidth=z['readEnded']-a['readBegan'])

def window(points,start,end):
    assert start<end
    a,z=bracket(points,start),bracket(points,end)
    lo=max(0,z['lower']-a['upper']);hi=z['upper']-a['lower']
    assert lo<=hi
    return dict(lower=lo,upper=hi,seconds=end-start,start=a,end=z,
                percentLower=lo/(end-start)*100,percentUpper=hi/(end-start)*100)

def diagnostic_contrast(before_off,before_on,after_off,after_on):
    # (afterON-afterOFF)-(beforeON-beforeOFF), interval arithmetic.
    lo=after_on['lower']-after_off['upper']-before_on['upper']+before_off['lower']
    hi=after_on['upper']-after_off['lower']-before_on['lower']+before_off['upper']
    assert lo<=hi
    return dict(lower=lo,upper=hi)

def upper95(intervals):
    """Conservative over every possible value inside six observed intervals.

    Let x be midpoints, e the unknown measurement errors, |e_i|<=d_i.
    mean(x+e)<=mean(x)+mean(d). By the triangle inequality for centered vectors,
    sd(x+e)<=sd(x)+sqrt(sum(d_i**2)/(n-1)). Add the one-sided t critical2.016.
    The midpoint is an interval center, not a reconstructed CPU sample.
    The statistical t approximation still requires its usual assumptions.
    """
    n=len(intervals);assert n==6
    assert all(finite(p['lower']) and finite(p['upper']) and p['lower']<=p['upper'] for p in intervals)
    centers=[(p['lower']+p['upper'])/2 for p in intervals]
    radii=[(p['upper']-p['lower'])/2 for p in intervals]
    spread=math.sqrt(sum(d*d for d in radii)/(n-1))
    nominal=statistics.mean(centers)+2.016*statistics.stdev(centers)/math.sqrt(n)
    allowance=statistics.mean(radii)+2.016*spread/math.sqrt(n)
    return dict(centerMean=statistics.mean(centers),nominalUpper95=nominal,
                measurementAllowance=allowance,conservativeUpper95=nominal+allowance,
                noInterpolation=True,statisticalAssumption='six paired t approximation, same host only; measurement interval allowance is deterministic')

def cadence(posts,planned,gap=.04):
    assert len(posts)==len(planned) and len(posts) in [368,1472] and gap==.04
    assert all(finite(x) for x in posts+planned)
    assert all(abs(t-planned[0]-i*gap)<1e-7 for i,t in enumerate(planned))
    gaps=[(z-a)*1000 for a,z in zip(posts,posts[1:])]
    phases=[(a-z)*1000 for a,z in zip(posts,planned)]
    # Proposed rate eligibility is one key in each prescribed40ms slot,
    # with the same75% minimum spacing. Strict legacy12ms status is retained.
    return dict(gapsMs=gaps,phaseMs=phases,meanGapMs=statistics.mean(gaps),
                onePerSlot=all(0<=x<gap*1000 for x in phases),
                rateMatched=all(0<=x<gap*1000 for x in phases) and abs(statistics.mean(gaps)-40)<=.03 and min(gaps)>=29.8,
                legacy12msMatched=min(phases)>=-.05 and max(phases)<=12)

def percentile(values,fraction):return sorted(values)[math.ceil(len(values)*fraction)-1]

def pair(a,z,holds_a,holds_z):
    assert len(holds_a)==len(holds_z)==368
    assert all(finite(x) and x>=0 for x in holds_a+holds_z)
    # Compare actual timing distributions, not identically aligned key times.
    transport=statistics.mean(abs(x-y) for x,y in zip(sorted(a['gapsMs']),sorted(z['gapsMs'])))
    aligned=[abs(x-y) for x,y in zip(a['phaseMs'],z['phaseMs'])]
    checks=dict(rate=a['rateMatched'] and z['rateMatched'],meanGap=abs(a['meanGapMs']-z['meanGapMs'])<=.03,
                gapTransportWithin1ms=transport<=1,
                gapP95Within2ms=abs(percentile(a['gapsMs'],.95)-percentile(z['gapsMs'],.95))<=2,
                phaseMedianWithin2ms=abs(percentile(a['phaseMs'],.5)-percentile(z['phaseMs'],.5))<=2,
                phaseP95Within2ms=abs(percentile(a['phaseMs'],.95)-percentile(z['phaseMs'],.95))<=2,
                alignedMeanWithin1ms=statistics.mean(aligned)<=1,
                alignedP95Within2ms=percentile(aligned,.95)<=2,
                alignedMaxWithin12ms=max(aligned)<=12,
                holdP95Within2ms=abs(percentile(holds_a,.95)-percentile(holds_z,.95))<=2)
    return dict(passed=all(checks.values()),checks=checks,gapTransportMs=transport,
                scope='proposed independent matched rate/distribution experiment; not exact per-key timestamp equivalence or old12ms pass')
