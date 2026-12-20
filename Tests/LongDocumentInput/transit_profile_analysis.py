"""Separate passive-listener evidence; never ordinary CPU acceptance."""
import math,statistics

def summary(v):
 return dict(count=len(v),minimum=min(v),p95=sorted(v)[math.ceil(len(v)*.95)-1],maximum=max(v),mean=statistics.mean(v)) if v else dict(count=0)

def associate_os_timestamps(row,profile,sidecar):
 """Resolve only unique same-producer HID timestamps in disjoint native-time
 post intervals. CGEvent defaults to zero; Quartz assigns its timestamp later,
 sometimes after post() returns. Never invent IDs or use ordinal-only matching.
 No event mutation, nearest-neighbour fallback, or adoption-metric change.
 """
 posts=row['sender']['downSequenceUptime'];n=len(posts)
 assert n in [368,1472] and sidecar['runPassed'] and sidecar['actualTextStored'] is False
 edges=[x for x in sidecar['edges'] if x['down'] and not x['modifier']]
 assert len(edges)==n and [x['postedAt'] for x in edges]==posts
 assert all(x['postReturnedAt']>=x['postedAt'] for x in edges)
 heads=[p for p in profile['points'] if p['location']==0 and p['sourcePID']==profile['producerPID']]
 assert len(heads)==n and len({x['eventTimestamp'] for x in heads})==n
 identities=[];bounds=[]
 for i,t in enumerate(posts):
  end=min(t+.030,posts[i+1] if i+1<n else t+.030)
  matches=[x for x in heads if t<=x['eventTimestamp']/1e9<end]
  assert len(matches)==1,'ambiguous/missing same-producer timestamp within disjoint 30ms post interval'
  identities.append(matches[0]['eventTimestamp']);bounds.append((matches[0]['eventTimestamp']/1e9-t)*1000)
 assert len(set(identities))==n
 return identities,dict(method='unique same-producer timestamp in disjoint native-time post interval; not timestamp read before CGEventPost',maximumPostToOSTimestampMs=max(bounds),minimumPostToOSTimestampMs=min(bounds),intervalLimitMs=30,keys=n)

def analyze(row,profile,sidecar=None):
 s=row['sender'];ids=s['originalEventTimestamps'];association=None
 if ids and all(x==0 for x in ids):
  assert sidecar is not None,'OS-assigned timestamps require independently checked post/producer intervals'
  ids,association=associate_os_timestamps(row,profile,sidecar)
 n=len(s['downSequenceUptime']);received=row['receiverOriginalEventTimestamps'];tags=row['receiverOriginalEventTags']
 assert n in [368,1472] and len(ids)==len(received)==len(tags)==n and len(set(ids))==n and all(type(t) is int and t>0 for t in ids)
 assert profile['modifiesEvents'] is False and profile['keysPosted']==profile['sourceChanges']==0 and not profile['actualTextStored']
 points=profile['points'];stages=[{} for _ in range(5)]
 for p in points:
  assert p['location'] in range(5) and p['eventTimestamp']>0 and math.isfinite(p['observedUptime'])
  stages[p['location']].setdefault(p['eventTimestamp'],[]).append(p)
 linked=[];missing=[];series={k:[] for k in ['postToHIDHead','HIDObservers','HIDToSession','sessionObservers','sessionToAnnotated','annotatedToWindow','viewHandler']}
 windows=sorted((x for x in row['receiverStages']['intervals'] if x['kind']==1),key=lambda x:x['ordinal']);assert len(windows)==n
 for i,identity in enumerate(ids):
  chain=[]
  for stage in [0,1]:
   candidates=stages[stage].get(identity,[])
   if len(candidates)!=1:break
   chain.append(candidates[0])
  if len(chain)!=2:missing.append(dict(ordinal=i,reason='source/HID timestamp not uniquely preserved'));continue
  tag=chain[1]['eventTag']
  for stage in [2,3,4]:
   candidates=[p for p in points if p['location']==stage and (p['eventTag']==tag if tag else p['eventTimestamp']==identity)]
   if len(candidates)!=1:break
   chain.append(candidates[0])
  if len(chain)!=5 or (tags[i]!=tag if tag else received[i]!=identity):missing.append(dict(ordinal=i,reason='origin or timestamp not uniquely preserved downstream'));continue
  v=[s['downSequenceUptime'][i]]+[p['observedUptime'] for p in chain]+[windows[i]['began']]
  deltas=[(z-a)*1000 for a,z in zip(v,v[1:])]
  keys=list(series)[:-1]
  for key,value in zip(keys,deltas):series[key].append(value)
  series['viewHandler'].append((row['receiverOriginalHandledTimes'][i]-row['receiverOriginalReceiptTimes'][i])*1000)
  linked.append(dict(ordinal=i,eventTimestamp=identity,eventTag=tag,notificationSpansMs=dict(zip(keys,deltas))))
 good=profile['producerIdentityValid'] and profile['allOwnTapsEnabled'] and profile['disabled']==0 and not profile['clipped'] and len(linked)==n
 return dict(timestampAssociation=association,linkedAll=bool(good),linkedKeys=len(linked),keys=n,missing=missing,stages={k:summary(v) for k,v in series.items()},negativeNotificationSpans=sum(v<0 for k,a in series.items() if k!='viewHandler' for v in a),linked=linked,ordinaryCPUEligible=False,scope='listen-only callback receipt times, not exact kernel traversal timestamps; preserve signed notification jitter; profile adds work; do not attribute an unprofiled outlier solely from these profiles')
