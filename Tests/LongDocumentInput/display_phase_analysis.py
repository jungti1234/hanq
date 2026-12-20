"""Additional producer start-phase proof; all existing CPU/timing margins unchanged."""
import math,statistics

def same_serialized_period(a,z):
 # Foundation JSON parsing/writing can move a Double by a few final bits.
 # At the supported periods eight ULPs are <6e-17s; even881 cycles are far
 # below the existing1e-8s target proof tolerance. No measured timestamp,
 # actual-rate, latency or CPU acceptance margin changes here.
 finite=lambda x:type(x) in [int,float] and math.isfinite(x) and .004<=x<=.05
 return bool(finite(a) and finite(z) and abs(a-z)<=8*max(math.ulp(a),math.ulp(z)))

def same_serialized_offset(a,z):
 finite=lambda x:type(x) in [int,float] and math.isfinite(x) and 0<=x<=64
 return bool(finite(a) and finite(z) and abs(a-z)<=8*max(math.ulp(a),math.ulp(z)))

def evidence(p,plan,target_phase=.5,aligned_offset=0):
 try:
  finite=lambda x:type(x) in [int,float] and math.isfinite(x)
  samples=p['samples'];period=p['period'];reference=p['reference'];base=p['base'];selected=p['selectionUptime'];first=p['firstDown'];end=p['finishedUptime'];brackets=p['clockBrackets']
  good=target_phase in [.5,.45,.35] and p['passed'] is True and p['clockVerified'] is True and p['callbackStopped'] is True and p['clipped'] is False and p['targetPhaseFraction']==target_phase
  if target_phase==.35:
   good=good and p.get('phaseSelectionSchema')==1 and p.get('phaseOverrideRequested') is True
  good=good and aligned_offset in [0,367*.04,1471*.04] and same_serialized_offset(p.get('alignedOffsetSeconds',0),aligned_offset)
  good=good and 8<=len(samples)<=256 and all(finite(x) and x>0 for x in samples)
  gaps=[z-a for a,z in zip(samples,samples[1:])]
  good=good and finite(period) and .004<=period<=.05 and abs(period-sorted(gaps)[len(gaps)//2])<1e-9 and all(abs(x-period)<=.0001 for x in gaps)
  good=good and all(finite(x) for x in [reference,base,selected,first,end]) and reference==samples[-1] and selected>0 and reference<=selected+period*2 and selected-reference<.2
  wanted=reference+period*target_phase+math.ceil((selected+6.5+aligned_offset-reference-period*target_phase)/period)*period-aligned_offset-6.5
  good=good and abs(base-wanted)<1e-7 and base>=selected-1e-8 and base-selected<=period+1e-8
  good=good and abs(first-base-6.5)<1e-8 and abs(first-plan['firstDown'])<1e-8 and end>=selected and end<=plan['idleStart']-.9
  good=good and len(brackets)==12 and all(len(b)==3 and all(finite(v) and v>0 for v in b) and b[0]-.000001<=b[1]<=b[2]+.000001 and b[2]>=b[0] for b in brackets)
  return dict(matched=bool(good),periodSeconds=period,targetPhaseFraction=target_phase,alignedOffsetSeconds=aligned_offset,scope='prescribed start or endpoint phase alignment only; callback stopped before CPU windows; all prescribed targets require the separate pacing proof; actual later display phase unmeasured')
 except (KeyError,TypeError,ValueError,ZeroDivisionError,OverflowError,IndexError):return dict(matched=False)
