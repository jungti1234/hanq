import Foundation
@main enum Tests {
 static func main(){
  let r=LongTransitRecorder(producerPID:7,capacity:5)
  r.observe(location:0,timestamp:1,sourcePID:0,time:1)
  r.observe(location:1,timestamp:1,sourcePID:8,time:1)
  precondition(r.points.isEmpty && r.admitted.isEmpty,"unowned input admitted")
  r.observe(location:0,timestamp:2,sourcePID:7,time:2)
  r.observe(location:1,timestamp:2,sourcePID:8,time:2.001)
  r.observe(location:2,timestamp:2,sourcePID:8,time:2.002)
  precondition(r.points.count==3 && r.admitted==[2],"owned timestamp failed through recipient tagging")
  for (loc,ts,time) in [(0,UInt64(0),3.0),(5,UInt64(3),3.0),(0,UInt64(4),Double.nan),(0,UInt64(5),-1)]{r.observe(location:loc,timestamp:ts,sourcePID:7,time:time)}
  precondition(r.points.count==3 && r.admitted.count==1)
  for i in 3...6{r.observe(location:0,timestamp:UInt64(i),sourcePID:7,time:Double(i))}
  precondition(r.points.count==5 && r.clipped)
  let tail=LongTransitRecorder(producerPID:7)
  tail.observe(location:1,timestamp:80,sourcePID:7,time:3)
  precondition(tail.points.count==1 && tail.admitted==[80],"owned producer at HID tail must be admitted")
  let tagged=LongTransitRecorder(producerPID:7)
  let tag=Int64(bitPattern:0x4852000000000123)
  tagged.observe(location:1,timestamp:99,sourcePID:7,tag:tag,time:4)
  tagged.observe(location:2,timestamp:100,sourcePID:8,tag:tag,time:4.001)
  tagged.observe(location:3,timestamp:101,sourcePID:0,tag:tag+1,time:4.002)
  precondition(tagged.points.count==2 && tagged.tags==[tag])
  let data=try! JSONEncoder().encode(r.points),text=String(data:data,encoding:.utf8)!
  precondition(!text.contains("keyCode") && !text.contains("characters") && !text.contains("flags"))
  print("PASS owned-producer admission, downstream timestamp identity, private-input rejection, invalid clocks, bounded retention and metadata-only encoding; no OS taps/keys/source actions")
 }
}
