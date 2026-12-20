import Foundation

// Opt-in profile evidence only. Admit timestamps from the owned synthetic
// producer at HID, then observe only those timestamps downstream. Never retain
// key codes, flags, characters, text or an event object; never modify an event.
final class LongTransitRecorder {
 struct Point:Codable {let location:Int,eventTimestamp:UInt64,sourcePID:Int,eventTag:Int64,observedUptime:Double}
 let producerPID:Int,capacity:Int
 private(set) var points:[Point]=[],admitted=Set<UInt64>(),tags=Set<Int64>(),clipped=false
 init(producerPID:Int,capacity:Int=6000){self.producerPID=producerPID;self.capacity=capacity;points.reserveCapacity(capacity);admitted.reserveCapacity(1500)}
 func observe(location:Int,timestamp:UInt64,sourcePID:Int,tag:Int64=0,time:Double){
  guard (0...4).contains(location),timestamp>0,time.isFinite,time>0 else{return}
  if [0,1].contains(location) && sourcePID==producerPID {admitted.insert(timestamp);if UInt64(bitPattern:tag)>>48==0x4852{tags.insert(tag)}}
  guard admitted.contains(timestamp) || (tag != 0 && tags.contains(tag)) else{return}
  guard points.count<capacity else{clipped=true;return}
  points.append(.init(location:location,eventTimestamp:timestamp,sourcePID:sourcePID,eventTag:tag,observedUptime:time))
 }
}
