"""Read-only companion evidence: failed captures also count as capture cost."""
import json,os,stat,time,uuid
from pathlib import Path
COUNTERS=['attempts','saved','limited','retired','unavailable','encodingFailures']

def read_owned(path,limit):
 fd=os.open(str(path),os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC)
 try:
  s=os.fstat(fd)
  assert stat.S_ISREG(s.st_mode) and s.st_uid==os.getuid() and s.st_mode&0o077==0 and 0<s.st_size<=limit
  data=os.read(fd,limit+1);assert len(data)==s.st_size
  return json.loads(data),s
 finally:os.close(fd)

def record_matches(r,s):
 fields=dict(device=s.st_dev,inode=s.st_ino,size=s.st_size,mtime=s.st_mtime_ns//10**9,mtimeNanos=s.st_mtime_ns%10**9,ctime=s.st_ctime_ns//10**9,ctimeNanos=s.st_ctime_ns%10**9)
 return all(type(r.get(k)) is int and r[k]==v for k,v in fields.items()) and stat.S_ISREG(s.st_mode) and s.st_uid==os.getuid() and s.st_mode&0o077==0

def snapshot(directory):
 root=Path(directory);began=time.monotonic();d=root.lstat();assert stat.S_ISDIR(d.st_mode) and d.st_uid==os.getuid() and d.st_mode&0o077==0
 index,identity=read_owned(root/'.automatic-ownership-v1.index',128*1024)
 assert index['schema']==1 and index['device']==d.st_dev and index['inode']==d.st_ino
 name=index['statusName'];assert name.startswith('.storage-') and name.endswith('.status') and str(uuid.UUID(name[9:-7])).upper()==name[9:-7].upper()
 value,s=read_owned(root/name,16*1024);assert value['schema']==1 and index['statusFile']['name']==name and record_matches(index['statusFile'],s)
 assert record_matches(index['statusFile'],(root/name).lstat()) and index['status']==value['status']
 assert all(record_matches(r,(root/r['name']).lstat()) for r in index['files'])
 counts=value['status'];assert all(type(counts[k]) is int and counts[k]>=0 for k in COUNTERS) and counts['attempts']==sum(counts[k] for k in COUNTERS[1:])
 return dict(directory=str(root),device=d.st_dev,inode=d.st_ino,statusName=name,status=counts,build=value['build'],readBegan=began,readEnded=time.monotonic(),ownershipValidated=True)

def compare(before,after):
 same=all(before[k]==after[k] for k in ['directory','device','inode','statusName']) and before.get('ownershipValidated') is True and after.get('ownershipValidated') is True
 delta={k:after['status'][k]-before['status'][k] for k in COUNTERS}
 monotone=all(v>=0 for v in delta.values())
 return dict(matched=bool(same and monotone),noCaptureAttempts=bool(same and monotone and delta['attempts']==0),deltas=delta,scope='interval covered by the supplied observations; consult native-clock boundary proof for actual coverage; failed/limited/retired/encoding store outcomes count too; internal uncompleted trace requests not directly instrumented; no user text read')
