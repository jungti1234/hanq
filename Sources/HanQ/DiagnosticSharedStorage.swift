import Foundation
import Darwin
import CryptoKit
import Compression

struct DiagnosticPackedFrame:Codable {
    let sequence:Int,milliseconds:Int,data:Data
    // RAM-only index avoids decoding every retained frame to collect the small
    // app metadata table. The existing packet's on-disk fields stay unchanged.
    var applicationReferences:UInt64=0
    private enum CodingKeys:String,CodingKey{case sequence,milliseconds,data}
    init(_ frame:InputIncidentTrace.Frame)throws{sequence=frame.sequence;milliseconds=frame.milliseconds;data=try DiagnosticPackedCodec.shared.encode(frame);applicationReferences=(frame.applications ?? frame.shapeEvidence?.applications)?.packed ?? 0}
    func unpack()throws->InputIncidentTrace.Frame{try DiagnosticPackedCodec.shared.decode(InputIncidentTrace.Frame.self,from:data)}
    func matches(_ other: Self) -> Bool {
        sequence == other.sequence && milliseconds == other.milliseconds &&
            applicationReferences == other.applicationReferences && data == other.data
    }
    var accountedBytes:Int{data.count+MemoryLayout<Self?>.stride+32}
}

// A capture copies small Data references, not the large optional Swift value
// payloads. Array copies share their buffers until mutated. No decoding is
// required on the archive writer's path.
enum DiagnosticPackets: RandomAccessCollection {
    case packed([DiagnosticPackedFrame])
    case shared(DiagnosticPostFrames)

    var startIndex: Int { 0 }
    var endIndex: Int {
        switch self {
        case .packed(let frames): return frames.count
        case .shared(let refs): return refs.count
        }
    }
    subscript(index: Int) -> DiagnosticPackedFrame {
        switch self {
        case .packed(let frames): return frames[index]
        case .shared(let refs): return refs[index].packet
        }
    }
}

struct DiagnosticFrameSelection:Encodable {
    let packets: DiagnosticPackets
    init(_ packets:[DiagnosticPackedFrame]){self.packets = .packed(packets)}
    init(stored: DiagnosticPackets) { packets = stored }
    var count:Int{packets.count}
    var last:InputIncidentTrace.Frame?{packets.last.flatMap{try? $0.unpack()}}
    func unpacked()throws->[InputIncidentTrace.Frame]{try packets.map{try $0.unpack()}}
    func encode(to encoder:Encoder)throws {
        var values=encoder.unkeyedContainer()
        for packet in packets{try values.encode(packet.unpack())}
    }
}

#if HANQ_DIAGNOSTIC_TESTING
// Legacy capture fixtures inspect the decoded view. Shipping storage uses
// throwing expansion and never traps on an unreadable packed frame.
extension DiagnosticFrameSelection:RandomAccessCollection {
    typealias Index=Int
    var startIndex:Int{packets.startIndex};var endIndex:Int{packets.endIndex}
    subscript(_ position:Int)->InputIncidentTrace.Frame{try! packets[position].unpack()}
}
#endif

final class DiagnosticFrameHistory {
    private var slots:[DiagnosticPackedFrame?]
    private var latestIndex:Int?,latest:InputIncidentTrace.Frame?
    private var head=0,count=0,bytes=0
    private(set) var dropped=0,encodingFailures=0,byteEvictions=0
    let maximumBytes:Int
    init(capacity:Int,maximumBytes:Int=8*1024*1024){slots=Array(repeating:nil,count:capacity);self.maximumBytes=maximumBytes}
    var isEmpty:Bool{slots.isEmpty}
    var accountedBytes:Int{bytes+slots.count*MemoryLayout<DiagnosticPackedFrame?>.stride+MemoryLayout<InputIncidentTrace.Frame>.stride}
    var retainedCount:Int{count}
    private func seal(){
        guard let index=latestIndex,let frame=latest,slots[index]==nil else{return}
        do {let packet=try DiagnosticPackedFrame(frame);slots[index]=packet;bytes+=packet.data.count+32}
        catch{encodingFailures+=1;OperationalDiagnostics.shared.record(.policy(.storageEncode,3))}
    }
    subscript(_ index:Int)->InputIncidentTrace.Frame? {
        get {guard slots.indices.contains(index) else{return nil};if index==latestIndex{return latest};return slots[index].flatMap{try? $0.unpack()}}
        set {
            guard slots.indices.contains(index) else{return}
            if index==latestIndex {
                if let old=slots[index]{bytes-=old.data.count+32;slots[index]=nil};latest=newValue;return
            }
            seal()
            if let old=slots[index]{bytes-=old.data.count+32;slots[index]=nil;if count==slots.count{head=(head+1)%slots.count;count-=1;dropped+=1}}
            if count==0{head=index}
            latestIndex=index;latest=newValue;count+=1
        }
    }
    func selection(from minimum:Int,through maximum:Int)->DiagnosticFrameSelection {
        seal();var result:[DiagnosticPackedFrame]=[]
        for i in 0..<count {if let packet=slots[(head+i)%slots.count],packet.milliseconds>=minimum,packet.milliseconds<=maximum{result.append(packet)}}
        return DiagnosticFrameSelection(result)
    }
    // Menu admission only needs the charge, not another array of frame references.
    func selectionMemoryCharge(from minimum:Int,through maximum:Int)->Int {
        seal();var result=0
        for i in 0..<count {if let packet=slots[(head+i)%slots.count],packet.milliseconds>=minimum,packet.milliseconds<=maximum{result+=packet.accountedBytes}}
        return result
    }
    func packet(at index:Int)->DiagnosticPackedFrame? {seal();return slots.isEmpty ? nil:slots[index]}
    func trim(now:Int){
        seal()
        while count>1 {
            guard let packet=slots[head] else{head=(head+1)%slots.count;count-=1;continue}
            guard packet.milliseconds<now-60000 || accountedBytes>maximumBytes else{break}
            if accountedBytes>maximumBytes{byteEvictions+=1}
            bytes-=packet.data.count+32;slots[head]=nil;head=(head+1)%slots.count;count-=1;dropped+=1
        }
    }
}

// Only the built-in destination may create HanQ Diagnostics. All writers
// share its identity, even when a critical event precedes detailed capture.
final class DiagnosticDefaultRoot {
    private let support: URL
    let directory: URL
    private let lock = NSLock()
    // File I/O on one lane must not hold up another lane (especially exit).
    // Only the identity table is shared. Its keys are the fixed directory names.
    private var identities: [String: (device: dev_t, inode: ino_t)] = [:]

    private func accept(_ name: String, _ info: stat) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let prior = identities[name] {
            return prior.device == info.st_dev && prior.inode == info.st_ino
        }
        identities[name] = (info.st_dev, info.st_ino)
        return true
    }

    init(applicationSupport: URL) {
        support = applicationSupport
        directory = applicationSupport.appendingPathComponent("HanQ Diagnostics", isDirectory: true)
            .appendingPathComponent("InputIncidents-v1", isDirectory: true)
    }

    func openDirectory(_ url: URL, create: Bool) throws -> Int32 {
        let ownership = OperationalFailure.policy(.storageOwnership, 1)
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        // Anchor each creation to an open directory. A racing mkdir must pass
        // the same ownership and identity checks as a pre-existing directory.
        func child(_ fd: Int32, _ name: String) throws -> Int32 {
            var next = openat(fd, name, flags)
            if next < 0, errno == ENOENT, create, lock.withLock({ identities[name] == nil }) {
                guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else {
                    throw OperationalFailure.posix(.storagePrepare, errno)
                }
                next = openat(fd, name, flags)
            }
            guard next >= 0 else { throw OperationalFailure.posix(.storagePrepare, errno) }
            var info = stat()
            guard fstat(next, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
                  accept(name, info) else {
                close(next)
                throw ownership
            }
            return next
        }

        let isRoot = url.path == directory.path
        guard isRoot || (url.deletingLastPathComponent().path == directory.path &&
            (url.lastPathComponent == DiagnosticSharedStore.directoryName ||
             DiagnosticCriticalJournal.laneDirectories.contains(url.lastPathComponent))) else { throw ownership }
        let base = open(support.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard base >= 0 else { throw OperationalFailure.posix(.storagePrepare, errno) }
        defer { close(base) }
        var info = stat()
        guard fstat(base, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw ownership }
        let parent = try child(base, directory.deletingLastPathComponent().lastPathComponent)
        defer { close(parent) }
        let root = try child(parent, directory.lastPathComponent)
        if isRoot { return root }
        defer { close(root) }
        return try child(root, url.lastPathComponent)
    }
}

enum DiagnosticOwnedIO {
    static func directory(_ url:URL,create:Bool=true)throws->Int32 {
        let parent=url.deletingLastPathComponent()
        for path in [parent.path,url.path] {
            var s=stat()
            if lstat(path,&s)<0 {
                guard create,errno==ENOENT else{throw OperationalFailure.posix(.storagePrepare,errno)}
                if mkdir(path,0o700)<0 && errno != EEXIST{throw OperationalFailure.posix(.storagePrepare,errno)}
                guard lstat(path,&s)==0 else{throw OperationalFailure.posix(.storagePrepare,errno)}
            }
            guard s.st_mode&S_IFMT==S_IFDIR,s.st_uid==getuid(),s.st_mode&0o077==0 else{throw OperationalFailure.policy(.storageOwnership,1)}
        }
        let fd=open(url.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw OperationalFailure.posix(.storagePrepare,errno)}
        return fd
    }
    static func regular(_ fd:Int32,maximum:Int)throws->stat {
        var s=stat();guard fstat(fd,&s)==0 else{throw OperationalFailure.posix(.storageOwnership,errno)}
        guard s.st_mode&S_IFMT==S_IFREG,s.st_uid==getuid(),s.st_mode&0o7777==0o600,s.st_nlink==1,s.st_size>=0,s.st_size<=maximum else{throw OperationalFailure.policy(.storageOwnership,2)}
        return s
    }
    static func same(_ a:stat,_ b:stat)->Bool {
        a.st_dev==b.st_dev && a.st_ino==b.st_ino && a.st_size==b.st_size &&
        a.st_mtimespec.tv_sec==b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec==b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec==b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec==b.st_ctimespec.tv_nsec
    }
    static func read(_ url:URL,maximum:Int)throws->Data {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{throw OperationalFailure.posix(.storageRead,errno)}
        defer{close(fd)};let before=try regular(fd,maximum:maximum)
        guard let data=try FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:maximum+1),data.count==before.st_size,
              same(before,try regular(fd,maximum:maximum)) else{throw OperationalFailure.policy(.storageOwnership,3)}
        return data
    }
    static func names(_ dir:Int32)throws->[String] {
        let copy=dup(dir);guard copy>=0,let stream=fdopendir(copy) else{if copy>=0{close(copy)};throw OperationalFailure.posix(.storageRead,errno)}
        defer{closedir(stream)};rewinddir(stream);var result:[String]=[]
        while let entry=readdir(stream){let name=withUnsafePointer(to:&entry.pointee.d_name){$0.withMemoryRebound(to:CChar.self,capacity:Int(MAXNAMLEN)+1){String(cString:$0)}};if name != "." && name != ".."{result.append(name)}}
        return result
    }
}

// Memory admission is independent of disk retention and time-window budgets.
// A lease follows a frozen capture through the writer and retry queue, so a
// stalled filesystem cannot leave an unaccounted pile of queued snapshots.
final class DiagnosticCaptureMemory {
    struct Status {let automatic:Int,manual:Int,peakAutomatic:Int,peakManual:Int}
    private let lock=NSLock()
    private var automatic=0,manual=0,peakAutomatic=0,peakManual=0
    static let automaticBudget = 16 * 1024 * 1024
    static let manualBudget = 8 * 1024 * 1024
    static func budget(manual: Bool) -> Int { manual ? manualBudget : automaticBudget }
    static let minimumMetadata = 64 * 1024
    func reserve(_ bytes:Int,manual isManual:Bool, leaving free: Int = 0)->Bool {
        lock.lock();defer{lock.unlock()}
        let remaining = Self.budget(manual: isManual) - (isManual ? manual : automatic)
        guard bytes >= 0, free >= 0, bytes <= remaining - free else { return false }
        if isManual{manual+=bytes;peakManual=max(peakManual,manual)}else{automatic+=bytes;peakAutomatic=max(peakAutomatic,automatic)}
        return true
    }
    func release(_ bytes:Int,manual isManual:Bool){lock.lock();defer{lock.unlock()};if isManual{manual-=bytes}else{automatic-=bytes}}
    func lease(_ bytes:Int,manual:Bool)->DiagnosticCaptureLease?{
        guard reserve(bytes,manual:manual) else{return nil};return DiagnosticCaptureLease(self,manual:manual,bytes:bytes)
    }
    // Estimate a three-second tail from the preceding ten seconds. Buy its
    // reference slots at admission. Keep one pool-wide margin for the payloads
    // those slots reference. Without a history, charge the first slot on use.
    func automaticPost(metadata: Int, historyCount: Int) -> DiagnosticCaptureLease? {
        guard metadata >= Self.minimumMetadata, metadata <= Self.automaticBudget else { return nil }
        guard historyCount >= 0 else { return nil }
        if historyCount == 0 { return lease(metadata, manual: false) }
        let slots = min(512, max(16, (min(65_536, historyCount) * 3 + 9) / 10))
        let credit = slots * DiagnosticCaptureLease.slot
        guard reserve(metadata + credit, manual: false, leaving: Self.minimumMetadata) else { return nil }
        return DiagnosticCaptureLease(self, manual: false, bytes: metadata + credit, prepaid: slots)
    }

    var status:Status {lock.lock();defer{lock.unlock()};return Status(automatic:automatic,manual:manual,peakAutomatic:peakAutomatic,peakManual:peakManual)}
}
// One invocation hands the same immutable packet to all overlapping
// automatic windows. Sealed runs also share their reference slots.
// A second encoding, even for the same sequence, gets a different charge.
final class DiagnosticPostPayload {
    let owner: DiagnosticCaptureMemory
    let charge: Int
    let packet: DiagnosticPackedFrame
    // Only the observation queue uses this hint. No reverse ownership, and
    // the packet received by a later window cannot keep earlier data alive.
    fileprivate weak var precedingBlock: DiagnosticPostBlock?

    init?(_ packet: DiagnosticPackedFrame, owner: DiagnosticCaptureMemory) {
        let charge = packet.data.count + 128
        guard owner.reserve(charge, manual: false) else { return nil }
        self.owner = owner
        self.charge = charge
        self.packet = packet
    }
    deinit { owner.release(charge, manual: false) }
}

// The newest packet is still editable. Once its successor arrives a
// contiguous, aligned run can be frozen. Different encodings of the same
// sequence have distinct payloads, so pointer equality is deliberately strict.
fileprivate final class DiagnosticPostBlock {
    static let width = 64
    // Move 63 of the original 64 slot charges here. The remaining slot
    // pays for the lease's block reference. No temporary double reservation.
    static let cost = (width - 1) * DiagnosticCaptureLease.slot
    let frames: [DiagnosticPostPayload]
    private let owner: DiagnosticCaptureMemory

    init(_ frames: [DiagnosticPostPayload], owner: DiagnosticCaptureMemory) {
        self.frames = frames
        self.owner = owner
    }

    deinit { owner.release(Self.cost, manual: false) }
}

// Never expand the list at handoff, while retrying writes or during export.
// A partial head and a mutable tail stay private to each lease.
struct DiagnosticPostFrames {
    private var head: [DiagnosticPostPayload] = []
    private var blocks: [DiagnosticPostBlock] = []
    private var tail: [DiagnosticPostPayload] = []
    fileprivate var count: Int { head.count + blocks.count * DiagnosticPostBlock.width + tail.count }
    fileprivate var slots: Int { head.count + blocks.count + tail.count }
    fileprivate var last: DiagnosticPostPayload? { tail.last }
    fileprivate subscript(index: Int) -> DiagnosticPostPayload {
        if index < head.count { return head[index] }
        let offset = index - head.count
        let width = DiagnosticPostBlock.width
        if offset < blocks.count * width { return blocks[offset / width].frames[offset % width] }
        return tail[offset - blocks.count * width]
    }

    fileprivate mutating func replaceLast(_ payload: DiagnosticPostPayload) {
        tail[tail.count - 1] = payload
    }

    // Seal only on append, after the next packet and slot have been funded.
    // A gap stays local. Later runs can still be shared.
    fileprivate mutating func append(_ payload: DiagnosticPostPayload, bytes: inout Int, prepaid: inout Int) {
        defer { tail.append(payload) }
        let width = DiagnosticPostBlock.width
        if tail.count < width {
            if !tail.isEmpty, payload.packet.sequence % width == 0, head.isEmpty, blocks.isEmpty {
                head = tail
                tail = []
            }
            return
        }
        guard tail.count == width,
              tail.capacity * MemoryLayout<DiagnosticPostPayload>.stride + 128 <= DiagnosticPostBlock.cost else { return }
        if let existing = payload.precedingBlock, existing.frames.elementsEqual(tail, by: { $0 === $1 }) {
            blocks.append(existing)
            // This lease did not supply the block. Its unused slots are
            // available to its next tail and refunded on finish.
            prepaid += width - 1
        } else {
            let block = DiagnosticPostBlock(tail, owner: payload.owner)
            bytes -= DiagnosticPostBlock.cost
            blocks.append(block)
            let start = tail[0].packet.sequence
            if start <= Int.max - width,
               tail.enumerated().allSatisfy({ $0.element.packet.sequence == start + $0.offset }) {
                payload.precedingBlock = block
            }
        }
        tail = []
    }

    fileprivate func matches(_ other: Self) -> Bool {
        head.elementsEqual(other.head, by: { $0 === $1 }) &&
            blocks.elementsEqual(other.blocks, by: { $0 === $1 }) &&
            tail.elementsEqual(other.tail, by: { $0 === $1 })
    }
}

// The pre-trigger range can be shared only when the complete immutable
// selection matches. Keep no strong cache after the last retry or write.
final class DiagnosticPrePayload {
    let owner: DiagnosticCaptureMemory
    let frames: DiagnosticFrameSelection
    let bytes: Int

    init?(_ frames: DiagnosticFrameSelection, owner: DiagnosticCaptureMemory) {
        let size = frames.packets.reduce(0) { $0 + $1.accountedBytes }
        guard owner.reserve(size, manual: false) else { return nil }
        self.owner = owner
        self.frames = frames
        bytes = size
    }
    func matches(_ other: DiagnosticFrameSelection) -> Bool {
        frames.packets.elementsEqual(other.packets) { $0.matches($1) }
    }
    deinit { owner.release(bytes, manual: false) }
}

final class DiagnosticCaptureLease {
    private let owner:DiagnosticCaptureMemory,manual:Bool
    private var bytes:Int
    private var prepaid: Int
    fileprivate init(_ owner: DiagnosticCaptureMemory, manual: Bool, bytes: Int, prepaid: Int = 0) {
        self.owner = owner
        self.manual = manual
        self.bytes = bytes
        self.prepaid = prepaid
    }
    func grow(_ amount:Int)->Bool{guard owner.reserve(amount,manual:manual) else{return false};bytes+=amount;return true}
    // Mutated on the observation queue only. Once frozen, the payloads
    // follow the phase into the pending writer until its last reference dies.
    private var payloads = DiagnosticPostFrames()
    private var pre: DiagnosticPrePayload?
    func preservePre(_ frameSet: inout DiagnosticFrameSelection, reusing last: DiagnosticPrePayload?) -> DiagnosticPrePayload? {
        guard !manual, pre == nil, prepaid == 0, payloads.count == 0 else { return nil }
        if let last, last.owner === owner, last.matches(frameSet) {
            pre = last
            frameSet = last.frames
        } else {
            pre = DiagnosticPrePayload(frameSet, owner: owner)
        }
        return pre
    }
    fileprivate func samePool(as other: DiagnosticCaptureLease) -> Bool {
        !manual && !other.manual && other.owner === owner
    }
    // One strong reference per observation, with room for array growth.
    // The pending writer reads this same immutable array after handoff.
    fileprivate static let slot = 2 * MemoryLayout<DiagnosticPostPayload>.stride
    var isAutomatic: Bool { !manual }
    var postCount: Int { payloads.count }
    var lastPacket: DiagnosticPackedFrame? { payloads.last?.packet }
    var automaticFrames: DiagnosticPackets? { manual ? nil : .shared(payloads) }

    func finishPost() {
        guard prepaid > 0 else { return }
        let unused = prepaid * Self.slot
        prepaid = 0
        bytes -= unused
        owner.release(unused, manual: false)
    }

    func preserve(_ packet: DiagnosticPackedFrame, replacing old: DiagnosticPackedFrame?,
                  shared: inout DiagnosticPostPayload?) -> Bool {
        if manual { return grow(max(0, packet.accountedBytes - (old?.accountedBytes ?? 0))) }
        if shared == nil { shared = DiagnosticPostPayload(packet, owner: owner) }
        guard pre == nil, let shared, shared.owner === owner, shared.packet.matches(packet) else { return false }
        if let old {
            guard old.sequence == packet.sequence, payloads.last?.packet.matches(old) == true else { return false }
            payloads.replaceLast(shared)
        } else {
            if prepaid > 0 { prepaid -= 1 }
            else if !grow(Self.slot) { return false }
            payloads.append(shared, bytes: &bytes, prepaid: &prepaid)
        }
        return true
    }
    // Called only after the capture has handed the frozen phase to the writer.
    func coversAutomaticPhase(_ frames: DiagnosticPackets, phase: Int) -> Bool {
        guard !manual, bytes >= DiagnosticCaptureMemory.minimumMetadata else { return false }
        if let pre {
            return phase == 0 && pre.matches(DiagnosticFrameSelection(stored: frames))
        }
        guard phase == 1, prepaid == 0,
              bytes >= DiagnosticCaptureMemory.minimumMetadata + payloads.slots * Self.slot,
              case .shared(let refs) = frames else { return false }
        return payloads.matches(refs)
    }
    deinit{owner.release(bytes,manual:manual)}
}

// Every file is immutable after publication. Frame references point directly to
// a file's own payload; resolving one never requires that file's capture window.
// Metadata chains checkpoint after 32 captures or one hour. Retention follows
// those two dependency kinds separately, preventing an endless reference chain.
struct DiagnosticPendingExport:Codable {
    struct Capture:Codable {let file:String,run:String,incident:Int,phase:Int}
    var schema=1,captures:[Capture]=[],journalFiles:[String:Int]=[:],unavailableSources:[String]=[]
    var incidentIDs:Set<String>{Set(captures.map{$0.run+":"+String($0.incident)})}
}

final class DiagnosticSharedStore {
    private static let manualWaitingLimit = 4
    private static let unreservedWaitingLimit = 64
    private static let reservedWaitingLimit = DiagnosticCaptureMemory.automaticBudget / DiagnosticCaptureMemory.minimumMetadata
    private static let automaticWaitingLimit = max(unreservedWaitingLimit, reservedWaitingLimit)

    // The phase being written has already left its queue. It can belong to
    // either kind, but there is only one such phase across both queues.
    static let maximumPendingPhases = manualWaitingLimit + automaticWaitingLimit + 1
    static func validPendingCounts(manual: Int, automatic: Int) -> Bool {
        manual <= manualWaitingLimit + 1 && automatic <= automaticWaitingLimit + 1
            && manual + automatic <= maximumPendingPhases
    }

    static let retentionSeconds:Double=72*60*60
    static let directoryName="Shared-v1"
    static let maximumFileBytes=16*1024*1024
    typealias FrameRange=DiagnosticArchiveReader.FrameRange
    typealias Header=DiagnosticArchiveReader.Header
    struct Payload:Codable {let fields:[String],frames:[DiagnosticPackedFrame],changes:[DiagnosticJSON.Change]}
    struct Input {let metadata:DiagnosticJSON,frames:DiagnosticPackets,run:String,incident:Int,phase:Int,trigger:Int,milliseconds:Int64;var lease:DiagnosticCaptureLease?=nil;var completion:((Bool)->Void)?=nil;var journalApplications:DiagnosticApplicationReferences?=nil;var journalInfo:DiagnosticApplicationSnapshot?=nil
        // Set by submit only. Logical bytes still describe the complete
        // pending export, regardless of the in-memory sharing ratio.
        var queuedCost = 0
        var fullyReserved = false
    }
    struct Stats:Codable {
        var submitted=0,saved=0,failures=0,rejected=0,writtenBytes=0,writeCalls=0,fsyncCalls=0
        var suppliedFrames=0,storedFrames=0,reusedFrames=0,retiredFiles=0,pendingBytes=0,incompleteFiles=0,cachedFrameBytes=0
        var lastFailure:OperationalFailure?=nil
    }
    private struct Record {let header:Header,identity:stat}
    private struct Cached {let packet:DiagnosticPackedFrame,file:String,index:Int}
    private final class Pending {
        let name:String,temporary:String,chunks:[Data],input:Input,header:Header,newFrames:[DiagnosticPackedFrame]
        let bytes:Int
        var fd:Int32 = -1,offset=0,linked=false,temporaryRemoved=false
        var chunkIndex=0,chunkOffset=0
        var identity:stat?
        var metadataPending:Pending?
        var metadataName:String?,metadataCheckpoint=false
        init(name:String,chunks:[Data],input:Input,header:Header,newFrames:[DiagnosticPackedFrame]){
            self.name=name;temporary=".shared-partial-"+UUID().uuidString;self.chunks=chunks;bytes=chunks.reduce(0){$0+$1.count};self.input=input;self.header=header;self.newFrames=newFrames
        }
        deinit{if fd>=0{close(fd)}}
    }
    let directory:URL
    private let space:DiagnosticSpaceGuard?
    private let preserve:Bool,clock:()->Double,retryClock:()->Double,writer:OperationalIO.Write
    typealias VectorWrite = (Int32, UnsafePointer<iovec>, Int32) -> Int
    private let vectorWriter: VectorWrite?
    private let lock=NSRecursiveLock()
    private var directoryIdentity:stat?,owner:String?,ownerIdentity:stat?,lockFD:Int32 = -1,lockIdentity:stat?
    private var records:[String:Record]=[:],cache:[Int:Cached]=[:],cacheRun=""
    static let maximumFrameCacheBytes=8*1024*1024
    private var metadata:DiagnosticJSON?,metadataFile:String?,metadataDepth=0,lastSavedAt=0.0
    private var pending:Pending?,waiting:[Input]=[],waitingBytes=0
    private var retryAt=0.0,retryDelay=1.0,blocked=false,lastPruned=0.0,loaded=false
    private var failureMilliseconds:Int64?
    private var counters=Stats()
    private(set) var hasVerifiedWrite=false
    var canRetry:Bool{lock.lock();defer{lock.unlock()};return !blocked && space?.blocksWrites != true}
    var pendingCount:Int{lock.lock();defer{lock.unlock()};return waiting.count+(pending==nil ? 0:1)}
    @discardableResult func retryForQuit()->Bool{lock.lock();defer{lock.unlock()};retryAt=0;return drain()}
    func storageIssue(retryScheduled:Bool)->DiagnosticStorageIssue? {
        lock.lock();defer{lock.unlock()}
        guard let failure=counters.lastFailure else{return nil}
        return DiagnosticStorageIssue(component:.detail,failure:failure,
            retry:(blocked || space?.blocksWrites == true) ? .stopped:(retryScheduled ? .automatic:.notScheduled),
            milliseconds:failureMilliseconds,pendingCount:waiting.count+(pending==nil ? 0:1))
    }
    func canAcceptManualCapture(frameBytes:Int,awaitingPosts:Int,awaitingPostBytes:Int)->Bool {
        lock.lock();defer{lock.unlock()}
        guard !blocked else{return false}
        // A healthy writer drains each phase. During an outage, leave room for
        // the open windows' posts and both phases of the proposed new request.
        if counters.lastFailure==nil,pending==nil,waiting.isEmpty{return true}
        let manual=waiting.filter{$0.trigger==1}
        let bytes=manual.reduce(0){$0+$1.frames.reduce(0){$0+$1.accountedBytes}+32768}
        return manual.count+awaitingPosts+2<=Self.manualWaitingLimit && bytes+awaitingPostBytes+frameBytes+2*32768<=DiagnosticCaptureMemory.manualBudget
    }
    init(directory:URL,preserve:Bool=false,clock:@escaping ()->Double={Date().timeIntervalSince1970},
         retryClock:@escaping ()->Double={ProcessInfo.processInfo.systemUptime},space:DiagnosticSpaceGuard?=nil,
         vectorWriter: VectorWrite? = nil, writer: OperationalIO.Write? = nil) {
        self.space=space
        self.directory=directory.appendingPathComponent(Self.directoryName,isDirectory:true);self.preserve=preserve
        self.clock=clock;self.retryClock=retryClock
        self.writer = writer ?? { Darwin.write($0, $1, $2) }
        // An injected scalar writer controls every write unless its caller supplies both.
        if let vectorWriter { self.vectorWriter = vectorWriter }
        else if writer == nil { self.vectorWriter = { Darwin.writev($0, $1, $2) } }
        else { self.vectorWriter = nil }
    }
    deinit{if lockFD>=0{close(lockFD)}}
    var stats:Stats {lock.lock();defer{lock.unlock()};var s=counters;s.pendingBytes=(pending?.bytes ?? 0)+(pending?.metadataPending?.bytes ?? 0)+waitingBytes;s.cachedFrameBytes=cache.values.reduce(0){$0+$1.packet.accountedBytes+128};return s}
    var lastCaptureIncident:Int {lock.lock();defer{lock.unlock()};return records.values.filter{($0.header.role ?? 0)==0}.map{$0.header.incident}.max() ?? 0}
    static func validName(_ name:String)->Bool {name.hasPrefix("shared-") && name.hasSuffix(".hqdiag") && UUID(uuidString:String(name.dropFirst(7).dropLast(7))) != nil}
    private func fail(_ error:Error, checkingSource: Bool = true){
        let failure=(error as? OperationalFailure) ?? OperationalFailure.capture(error,stage:.storageWrite)
        space?.report(failure, checkAccess: checkingSource)
        counters.failures+=1;counters.lastFailure=failure
        failureMilliseconds=Int64(clock()*1000)
        if !DiagnosticStorageRecovery.transient(failure),failure.domain != .cocoa{blocked=true}
        if blocked {
            // A later retry can become unsafe. Keep its evidence queued, but
            // do not leave a manual request promising retries that have stopped.
            pending?.input.completion?(false)
            for input in waiting{input.completion?(false)}
        }
        retryAt=retryClock()+retryDelay;retryDelay=min(60,retryDelay*2)
        OperationalDiagnostics.shared.record(failure)
    }
    private func openDirectory()throws->Int32 {
        let readOnly = space?.blocksWrites == true
        let fd = try space?.defaultRoot?.openDirectory(directory, create: !readOnly && directoryIdentity == nil)
            ?? DiagnosticOwnedIO.directory(directory,create: !readOnly)
        do {
            var s=stat();guard fstat(fd,&s)==0 else{throw OperationalFailure.posix(.storagePrepare,errno)}
            if let prior=directoryIdentity,prior.st_dev != s.st_dev || prior.st_ino != s.st_ino{throw OperationalFailure.policy(.storageOwnership,4)}
            directoryIdentity=s
            if lockFD<0 {
                let file=openat(fd,"writer.lock",(readOnly ? O_RDONLY : O_RDWR|O_CREAT)|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,0o600)
                guard file>=0 else{throw OperationalFailure.posix(.storageOwnership,errno)}
                do {let state=try DiagnosticOwnedIO.regular(file,maximum:4096);guard flock(file,LOCK_EX|LOCK_NB)==0 else{throw OperationalFailure.posix(.storageOwnership,errno)};lockFD=file;lockIdentity=state}
                catch{close(file);throw error}
            }else {
                var s=stat();guard let previous=lockIdentity,fstatat(fd,"writer.lock",&s,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(previous,s) else{throw OperationalFailure.policy(.storageOwnership,5)}
            }
            let ownerName="owner-v1.json"
            if owner==nil {
                let url=directory.appendingPathComponent(ownerName)
                var existing=stat()
                if fstatat(fd,ownerName,&existing,AT_SYMLINK_NOFOLLOW)<0 {
                    guard !readOnly,errno==ENOENT else{throw OperationalFailure.posix(.storageOwnership,errno)}
                    let temporary=".owner-partial-"+UUID().uuidString
                    let file=openat(fd,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
                    guard file>=0 else{throw OperationalFailure.posix(.storageOwnership,errno)};defer{close(file)}
                    let data=try JSONEncoder().encode(["schema":"1","owner":UUID().uuidString])
                    if let error=writeAll(data,to:file){throw error}
                    counters.fsyncCalls+=1;guard fsync(file)==0 else{throw OperationalFailure.posix(.storageWrite,errno)}
                    guard linkat(fd,temporary,fd,ownerName,0)==0 else{throw OperationalFailure.posix(.storagePublish,errno)}
                    guard unlinkat(fd,temporary,0)==0 else{throw OperationalFailure.posix(.storagePublish,errno)}
                    counters.fsyncCalls+=1;guard fsync(fd)==0 else{throw OperationalFailure.posix(.storageWrite,errno)}
                }
                let data=try DiagnosticOwnedIO.read(url,maximum:4096)
                let value=try JSONDecoder().decode([String:String].self,from:data)
                guard value["schema"]=="1",let id=value["owner"],UUID(uuidString:id) != nil else{throw OperationalFailure.policy(.storageOwnership,6)}
                var info=stat();guard fstatat(fd,ownerName,&info,AT_SYMLINK_NOFOLLOW)==0 else{throw OperationalFailure.posix(.storageOwnership,errno)}
                owner=id;ownerIdentity=info
            }else {
                var info=stat();guard let old=ownerIdentity,fstatat(fd,ownerName,&info,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(old,info) else{throw OperationalFailure.policy(.storageOwnership,6)}
            }
            if !loaded {
                for name in try DiagnosticOwnedIO.names(fd) {
                    if name.hasPrefix(".shared-partial-") || name.hasPrefix(".owner-partial-"){counters.incompleteFiles+=1;continue}
                    guard Self.validName(name) else{continue}
                    let (header,state)=try Self.readHeader(directory.appendingPathComponent(name))
                    guard header.owner==owner else{throw OperationalFailure.policy(.storageOwnership,7)}
                    records[name]=Record(header:header,identity:state)
                };loaded=true
            }
            if counters.lastFailure != nil {
                // Resuming after a filesystem outage must not reuse references
                // to a file that was replaced or changed while writing paused.
                for (name,record) in records {
                    var actual=stat()
                    guard fstatat(fd,name,&actual,AT_SYMLINK_NOFOLLOW)==0 else{throw OperationalFailure.posix(.storageRead,errno)}
                    guard DiagnosticOwnedIO.same(record.identity,actual),actual.st_mode&S_IFMT==S_IFREG,
                          actual.st_uid==getuid(),actual.st_mode&0o7777==0o600,actual.st_nlink==1 else{
                        throw OperationalFailure.policy(.storageOwnership,9)
                    }
                }
            }
            return fd
        }catch{close(fd);throw error}
    }
    private func writeAll(_ data:Data,to fd:Int32)->OperationalFailure? {
        OperationalIO.writeAll(data,to:fd,stage:.storageWrite,write:{[self] fd,p,n in
            counters.writeCalls+=1;let count=writer(fd,p,n);if count>0{counters.writtenBytes+=count};return count
        })
    }
    @discardableResult func prepare()->Bool {
        lock.lock();defer{lock.unlock()}
        if space?.blocksWrites == true {
            // A review may need to load the on-disk index after a cold launch.
            // Never prune or issue a recovery write while suspended.
            do { let dir = try openDirectory(); close(dir); return true }
            catch { return false }
        }
        guard !blocked,retryClock()>=retryAt else{return false}
        do {
            let dir=try openDirectory();defer{close(dir)};try prune(dir)
            // Merely opening an export window cannot prove failed writes recovered.
            if counters.lastFailure != nil {
                guard pending==nil,waiting.isEmpty else{return false}
                try verifyRecoveryWrite(dir)
            }
            counters.lastFailure=nil;retryAt=0;retryDelay=1;return true
        }catch{fail(error);return false}
    }
    @discardableResult func save(_ capture:InputIncidentTrace.Capture,lease:DiagnosticCaptureLease?=nil,completion:((Bool)->Void)?=nil)->Bool {
        do {
            var header=capture;header.frames=DiagnosticFrameSelection([])
            let value=try JSONDecoder().decode(DiagnosticJSON.self,from:JSONEncoder().encode(header))
            var input = Input(metadata:value,frames:capture.frames.packets,run:capture.runID,incident:capture.incident,phase:capture.phase,trigger:capture.trigger.rawValue,milliseconds:Int64(clock()*1000),lease:lease,completion:completion)
            if capture.phase == 0, let refs = capture.capturePreservation?.requests.first?.journalApplications {
                let ids = DiagnosticApplicationReferences.ids(refs.packed)
                let records = capture.applicationInfo?.records.filter { ids.contains($0.id) } ?? []
                let unavailable = ids.subtracting(records.map(\.id)).sorted()
                input.journalApplications = refs
                input.journalInfo = DiagnosticApplicationSnapshot(records: records, unavailableReferences: unavailable)
            }
            return submit(input)
        }catch{lock.lock();fail(error);lock.unlock();completion?(false);return false}
    }
    @discardableResult func submit(_ input:Input)->Bool {
        lock.lock();defer{lock.unlock()};counters.submitted+=1
        let frameBytes = input.frames.reduce(0) { $0 + $1.accountedBytes }
        let cost = frameBytes + 32768
        let manual = input.trigger == 1
        let kind = waiting.filter { ($0.trigger == 1) == manual }
        let sameKind = kind.reduce(0) { $0 + $1.queuedCost }
        let reserved = !manual && input.lease?.coversAutomaticPhase(input.frames, phase: input.phase) == true

        // Automatic captures already own both phase reservations. A second,
        // smaller count limit could discard a post even when it was fully funded.
        // Keep the independent manual and unreserved submission limits.
        let phaseLimit: Int
        if manual {
            phaseLimit = Self.manualWaitingLimit
        } else if reserved {
            phaseLimit = Self.reservedWaitingLimit
        } else {
            phaseLimit = Self.unreservedWaitingLimit
        }
        // When all waiting automatic phases carry their own reservations in
        // the very same pool, their logical byte count can exceed the pool.
        // No manual or unleased input qualifies for this path.
        func reservedQueue() -> Bool {
            guard reserved, let incoming = input.lease else { return false }
            return kind.allSatisfy { item in
                item.fullyReserved && item.run == input.run && item.lease?.samePool(as: incoming) == true
            }
        }
        if let lease = input.lease, pending?.input.lease === lease || waiting.contains(where: { $0.lease === lease }) {
            counters.rejected += 1
            disposition(input, 6)
            input.completion?(false)
            return false
        }
        guard kind.count < phaseLimit, sameKind + cost <= DiagnosticCaptureMemory.budget(manual: manual) || reservedQueue() else {
            counters.rejected += 1
            disposition(input, 6)
            input.completion?(false)
            return false
        }
        var queued = input
        queued.queuedCost = cost
        queued.fullyReserved = reserved
        waiting.append(queued)
        waitingBytes += cost
        _ = drain()
        let completed=pending==nil && waiting.isEmpty && counters.lastFailure==nil
        if !completed{disposition(input,8)}
        return completed
    }
    @discardableResult func drain()->Bool {
        lock.lock();defer{lock.unlock()}
        guard space?.blocksWrites != true else { return false }
        guard !blocked,retryClock()>=retryAt else{return false}
        do {
            let dir=try openDirectory();defer{close(dir)}
            if counters.lastFailure != nil,pending==nil,waiting.isEmpty{try verifyRecoveryWrite(dir)}
            while pending != nil || !waiting.isEmpty {
                guard space?.blocksWrites != true else { return false }
                if pending == nil {
                    pending = try plan(waiting[0])
                    waitingBytes -= waiting.removeFirst().queuedCost
                }
                guard let p=pending else{break}
                try publish(p,dir:dir)
                disposition(p.input,1)
                pending=nil;counters.saved+=1;counters.lastFailure=nil;hasVerifiedWrite=true;retryAt=0;retryDelay=1
                p.input.completion?(true)
            }
            if clock()-lastSavedAt>65{cache.removeAll()}
            try prune(dir);counters.lastFailure=nil;return true
        }catch{fail(error);return false}
    }
    // Only a user-requested restart may probe a suspended writer. A menu
    // refresh, a review and the retry timer never create files to check access.
    func verifyRestartAccess() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !blocked else { return false }
        do {
            let fd = try space?.defaultRoot?.openDirectory(directory, create: directoryIdentity == nil)
                ?? DiagnosticOwnedIO.directory(directory)
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { return false }
            if let old = directoryIdentity, old.st_dev != info.st_dev || old.st_ino != info.st_ino { return false }
            try verifyRecoveryWrite(fd)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    // Verify a fresh file without replacing any pending payload.
    private func verifyRecoveryWrite(_ dir:Int32)throws {
        let name=".storage-check-"+UUID().uuidString
        let fd=openat(dir,name,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{throw OperationalFailure.posix(.storageWrite,errno)}
        var created=stat()
        guard fstat(fd,&created)==0 else{close(fd);throw OperationalFailure.posix(.storageWrite,errno)}
        defer{
            var current=stat()
            if fstatat(dir,name,&current,AT_SYMLINK_NOFOLLOW)==0,current.st_dev==created.st_dev,current.st_ino==created.st_ino{unlinkat(dir,name,0)}
            close(fd)
        }
        let data=Data(UUID().uuidString.utf8)
        if let error=writeAll(data,to:fd){throw error}
        counters.fsyncCalls+=1
        guard fsync(fd)==0,lseek(fd,0,SEEK_SET)==0 else{throw OperationalFailure.posix(.storageWrite,errno)}
        guard try FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:data.count+1)==data else{throw OperationalFailure.policy(.storageRead,1)}
        hasVerifiedWrite=true
    }
    private func disposition(_ input:Input,_ code:Int){
        var context=DiagnosticCriticalJournal.Context(trace:input.run,incident:input.incident,sequence:input.frames.last?.sequence ?? 0,lane:0,kind:input.trigger,category:input.phase,count:input.frames.count,episode:0)
        if case .object(let root)=input.metadata,case .object(let preservation)?=root["capturePreservation"],case .array(let requests)?=preservation["requests"],case .object(let first)?=requests.first,case .string(let id)?=first["requestID"]{context.requestID=id}
        context.applicationReferences=input.journalApplications
        context.applicationInfo=input.journalInfo
        OperationalDiagnostics.shared.record(.policy(.captureDisposition,code),context:context,observation:true)
    }
    private func plan(_ input:Input)throws->Pending {
        if cacheRun != input.run{metadata=nil;metadataFile=nil;metadataDepth=0}
        if cacheRun != input.run || clock()-lastSavedAt>65{cache.removeAll();cacheRun=input.run}
        if let newest=input.frames.map(\.milliseconds).max(){cache=cache.filter{$0.value.packet.milliseconds>=newest-65000 && records[$0.value.file] != nil}}
        let name="shared-"+UUID().uuidString+".hqdiag"
        var frames:[DiagnosticPackedFrame]=[],ranges:[FrameRange]=[]
        for packet in input.frames {
            let file:String,index:Int
            if let prior=cache[packet.sequence],prior.packet.data==packet.data {file=prior.file;index=prior.index}
            else {file=name;index=frames.count;frames.append(packet)}
            if let last=ranges.last,last.file==file,last.first+last.count==index{ranges[ranges.count-1].count+=1}
            else{ranges.append(FrameRange(file:file,first:index,count:1))}
        }
        let base=(metadataDepth<32 && clock()-lastSavedAt<3600 && metadataFile.flatMap{records[$0]} != nil) ? metadataFile:nil
        let changes=DiagnosticJSON.changes(from:base==nil ? .object([:]):metadata ?? .object([:]),to:input.metadata)
        let metadataName="shared-"+UUID().uuidString+".hqdiag"
        let meta=try makePending(name:metadataName,input:input,frames:[],ranges:[],changes:changes,base:base,role:1)
        let result=try makePending(name:name,input:input,frames:frames,ranges:ranges,changes:[],base:metadataName,role:0)
        result.metadataPending=meta;result.metadataName=metadataName;result.metadataCheckpoint=base==nil
        return result
    }
    private func makePending(name:String,input:Input,frames:[DiagnosticPackedFrame],ranges:[FrameRange],changes:[DiagnosticJSON.Change],base:String?,role:Int,exportOwner:String?=nil)throws->Pending {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let payload=try DiagnosticPayloadStream.encode(fields:role==1 ? []:DiagnosticPackedCodec.shared.fields,frames:frames,changes:changes)
        var hash=SHA256();for chunk in payload.chunks{hash.update(data:chunk)}
        var header=Header(schema:1,owner:exportOwner ?? owner!,runID:input.run,incident:input.incident,phase:input.phase,trigger:input.trigger,
            milliseconds:input.milliseconds,metadataBase:base,ranges:ranges,frameCount:role==1 ? 0:input.frames.count,ownFrameCount:frames.count,
            rawBytes:payload.rawBytes,compressed:payload.compressed,digest:hash.finalize().map{String(format:"%02x",$0)}.joined())
        header.role=role
        let h=try encoder.encode(header);guard h.count<=1024*1024 else{throw DiagnosticPackedError.oversized}
        var size=UInt32(h.count).littleEndian,prefix=Data("HQSHR001".utf8)
        withUnsafeBytes(of:&size){prefix.append(contentsOf:$0)}
        guard prefix.count+h.count+payload.bytes<=Self.maximumFileBytes else{throw DiagnosticPackedError.oversized}
        return Pending(name:name,chunks:[prefix,h]+payload.chunks,input:input,header:header,newFrames:frames)
    }
    private func publish(_ p:Pending,dir:Int32)throws {
        if let meta=p.metadataPending{try publishBytes(meta,dir:dir);p.metadataPending=nil}
        try publishBytes(p,dir:dir)
        for (index,packet) in p.newFrames.enumerated(){cache[packet.sequence]=Cached(packet:packet,file:p.name,index:index)}
        // This lookup is an optimization, not retained evidence. Keep it bounded
        // even when 65 seconds of high-rate observations exceed the history
        // budget; an evicted lookup merely stores that frame again next time.
        var cacheBytes=cache.values.reduce(0){$0+$1.packet.accountedBytes+128}
        if cacheBytes>Self.maximumFrameCacheBytes {
            for entry in cache.sorted(by:{$0.value.packet.milliseconds==$1.value.packet.milliseconds ? $0.key<$1.key:$0.value.packet.milliseconds<$1.value.packet.milliseconds}) {
                guard cacheBytes>Self.maximumFrameCacheBytes else{break}
                cacheBytes-=entry.value.packet.accountedBytes+128;cache.removeValue(forKey:entry.key)
            }
        }
        metadata=p.input.metadata;metadataFile=p.metadataName;metadataDepth=p.metadataCheckpoint ? 1:metadataDepth+1;lastSavedAt=clock()
        counters.suppliedFrames+=p.input.frames.count;counters.storedFrames+=p.newFrames.count;counters.reusedFrames+=p.input.frames.count-p.newFrames.count
    }
    // Pin at most three buffers for one syscall. The prefix, header and first
    // body chunk normally fit in one batch. Never concatenate the payload.
    private func writeBatch(_ p: Pending) throws -> Int {
        let i = p.chunkIndex
        func checked(_ result: Int, requested: Int) throws -> Int {
            let code = errno
            counters.writeCalls += 1
            if result < 0 {
                if code == EINTR { return 0 }
                throw OperationalFailure.posix(.storageWrite, code)
            }
            guard result > 0, result <= requested else { throw OperationalFailure.policy(.storageWrite, 1) }
            return result
        }
        return try p.chunks[i].withUnsafeBytes { first in
            let start = first.baseAddress!.advanced(by: p.chunkOffset)
            let remaining = first.count - p.chunkOffset
            guard let vectorWriter, i + 1 < p.chunks.count else {
                return try checked(writer(p.fd, start, remaining), requested: remaining)
            }
            let third = i + 2 < p.chunks.count ? p.chunks[i + 2] : Data()
            return try p.chunks[i + 1].withUnsafeBytes { second in
                try third.withUnsafeBytes { last in
                    try withUnsafeTemporaryAllocation(of: iovec.self, capacity: 3) { v in
                        v[0] = iovec(iov_base: UnsafeMutableRawPointer(mutating: start), iov_len: remaining)
                        v[1] = iovec(iov_base: UnsafeMutableRawPointer(mutating: second.baseAddress), iov_len: second.count)
                        v[2] = iovec(iov_base: UnsafeMutableRawPointer(mutating: last.baseAddress), iov_len: last.count)
                        let size = remaining + second.count + last.count
                        return try checked(vectorWriter(p.fd, v.baseAddress!, last.isEmpty ? 2 : 3), requested: size)
                    }
                }
            }
        }
    }

    private func publishBytes(_ p:Pending,dir:Int32)throws {
        if p.fd<0 {
            p.fd=openat(dir,p.temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard p.fd>=0 else{throw OperationalFailure.posix(.storagePublish,errno)}
        }
        var actual=stat()
        guard fstat(p.fd,&actual)==0,actual.st_mode&S_IFMT==S_IFREG,actual.st_uid==getuid(),actual.st_mode&0o7777==0o600,
              actual.st_nlink==(p.linked && !p.temporaryRemoved ? 2:1),actual.st_size==p.offset else{throw OperationalFailure.policy(.storageOwnership,10)}
        if let previous=p.identity, !DiagnosticOwnedIO.same(previous,actual){throw OperationalFailure.policy(.storageOwnership,10)}
        var named=stat()
        guard fstatat(dir,p.temporaryRemoved ? p.name:p.temporary,&named,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(actual,named) else{throw OperationalFailure.policy(.storageOwnership,10)}
        if p.linked{guard fstatat(dir,p.name,&named,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(actual,named) else{throw OperationalFailure.policy(.storageOwnership,10)}}
        defer{var state=stat();if fstat(p.fd,&state)==0{p.identity=state}}
        while p.chunkIndex < p.chunks.count {
            // A short write can stop inside any vector, including the header.
            // Persist exactly the completed prefix across backoff and recovery.
            var written = try writeBatch(p)
            p.offset += written
            counters.writtenBytes += written
            while written > 0 {
                let remaining = p.chunks[p.chunkIndex].count - p.chunkOffset
                if written < remaining {
                    p.chunkOffset += written
                    break
                }
                written -= remaining
                p.chunkIndex += 1
                p.chunkOffset = 0
            }
        }
        counters.fsyncCalls+=1;guard fsync(p.fd)==0 else{throw OperationalFailure.posix(.storageWrite,errno)}
        if !p.linked {guard linkat(dir,p.temporary,dir,p.name,0)==0 else{throw OperationalFailure.posix(.storagePublish,errno)};p.linked=true}
        if !p.temporaryRemoved{guard unlinkat(dir,p.temporary,0)==0 else{throw OperationalFailure.posix(.storagePublish,errno)};p.temporaryRemoved=true}
        counters.fsyncCalls+=1;guard fsync(dir)==0 else{throw OperationalFailure.posix(.storagePublish,errno)}
        let state=try DiagnosticOwnedIO.regular(p.fd,maximum:Self.maximumFileBytes)
        records[p.name]=Record(header:p.header,identity:state)
    }
    private func prune(_ dir:Int32)throws {
        guard !preserve,clock()-lastPruned>=60 || lastPruned==0 else{return}
        let now=Int64(clock()*1000),age=Int64(Self.retentionSeconds*1000)
        var latest:[String:Int64]=[:]
        for record in records.values{let h=record.header,key=h.runID+":"+String(h.incident);latest[key]=max(latest[key] ?? 0,h.milliseconds)}
        let roots=records.filter{let h=$0.value.header,end=latest[h.runID+":"+String(h.incident)]!;return (h.role ?? 0)==0 && (now<end || now-end<age)}.map(\.key)
        var keep=Set(roots),metadataNeeded=Set(roots),work=roots
        for (name,record) in records where record.header.role==1 && now-record.header.milliseconds<age {keep.insert(name);metadataNeeded.insert(name);work.append(name)}
        // Frame dependencies do not recursively retain unrelated capture data.
        for root in roots{for r in records[root]!.header.ranges{keep.insert(r.file)}}
        while let name=work.popLast(){if let base=records[name]?.header.metadataBase,metadataNeeded.insert(base).inserted{keep.insert(base);work.append(base)}}
        for (name,record) in records where !keep.contains(name) {
            var actual=stat();guard fstatat(dir,name,&actual,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(record.identity,actual) else{throw OperationalFailure.policy(.storageOwnership,8)}
            guard unlinkat(dir,name,0)==0 else{throw OperationalFailure.posix(.storagePrune,errno)}
            records.removeValue(forKey:name);counters.retiredFiles+=1
        }
        lastPruned=clock()
    }
    static func readHeader(_ url:URL)throws->(Header,stat) {
        do{return try DiagnosticArchiveReader.readHeader(url)}
        catch{throw (error as? OperationalFailure) ?? OperationalFailure.capture(error,stage:.storageRead)}
    }
    struct Expanded {let header:Header,metadata:DiagnosticJSON,frames:[InputIncidentTrace.Frame],dependencies:Set<String>}
    static func expand(_ name:String,in directory:URL,includeFrames:Bool=true)throws->Expanded {
        let result=try DiagnosticArchiveReader.expand(name,in:directory,includeFrames:includeFrames)
        let frames=try result.frames.map{try JSONDecoder().decode(InputIncidentTrace.Frame.self,from:JSONSerialization.data(withJSONObject:$0))}
        return Expanded(header:result.header,metadata:result.metadata,frames:frames,dependencies:result.dependencies)
    }
    func copySnapshot(into destination:URL, request:DiagnosticSnapshotRequest = DiagnosticSnapshotRequest())throws {
        lock.lock();defer{lock.unlock()}
        try request.check()
        _ = drain();let dir=try openDirectory();defer{close(dir)}
        let total=records.count
        request.report(.copying,0,total)
        for (index,entry) in records.enumerated() {
            try request.check()
            let (name,record)=entry
            var actual=stat();guard fstatat(dir,name,&actual,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(actual,record.identity) else{throw OperationalFailure.policy(.storageOwnership,9)}
            let source=directory.appendingPathComponent(name),target=destination.appendingPathComponent(name)
            try FileManager.default.copyItem(at:source,to:target)
            let sourceHash=try DiagnosticArchiveIO.scan(source,maximum:Self.maximumFileBytes,check:request.check)
            let targetHash=try DiagnosticArchiveIO.scan(target,maximum:Self.maximumFileBytes,check:request.check)
            guard sourceHash.bytes==targetHash.bytes,sourceHash.digest==targetHash.digest,fstatat(dir,name,&actual,AT_SYMLINK_NOFOLLOW)==0,DiagnosticOwnedIO.same(actual,record.identity) else{throw DiagnosticPackedError.invalid}
            request.report(.copying,index+1,total)
        }
        try request.check()
        let data=try JSONEncoder().encode(stats);let path=destination.appendingPathComponent("shared-storage-status.json")
        try data.write(to:path,options:.withoutOverwriting);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
    }
    /// Copy verified published files, then make independent archives from the
    /// still-owned packed inputs. Never resume/acknowledge a failed transaction
    /// merely because its export copy succeeded. A failed disk snapshot cannot
    /// leak partially copied or untrusted shared dependencies into the review.
    func copyReviewSnapshot(into destination:URL,request:DiagnosticSnapshotRequest)throws->DiagnosticPendingExport {
        lock.lock();defer{lock.unlock()}
        var result=DiagnosticPendingExport()
        let staging=destination.appendingPathComponent(".shared-review-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:staging)}
        var copied=false
        do{try request.check();try copySnapshot(into:staging,request:request);copied=true}
        catch{try request.check();fail(error, checkingSource: false);result.unavailableSources.append("shared")}
        if copied {
            for file in try FileManager.default.contentsOfDirectory(at:staging,includingPropertiesForKeys:nil){
                try request.check()
                try FileManager.default.moveItem(at:file,to:destination.appendingPathComponent(file.lastPathComponent))
            }
        }else{
            try Self.writeExport(try JSONEncoder().encode(stats),to:destination.appendingPathComponent("shared-storage-status.json"))
        }
        let inputs=(pending.map{[$0.input]} ?? [])+waiting
        let exportOwner=UUID().uuidString
        for input in inputs {
            try request.check()
            let name="shared-"+UUID().uuidString+".hqdiag"
            let ranges=input.frames.isEmpty ? []:[FrameRange(file:name,first:0,count:input.frames.count)]
            let item=try makePending(name:name,input:input,frames:Array(input.frames),ranges:ranges,
                changes:DiagnosticJSON.changes(from:.object([:]),to:input.metadata),base:nil,role:0,exportOwner:exportOwner)
            let url=destination.appendingPathComponent(name)
            let fd=open(url.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard fd>=0 else{throw OperationalFailure.posix(.storagePublish,errno)}
            defer{close(fd)}
            for chunk in item.chunks {
                try request.check()
                if let failure=OperationalIO.writeAll(chunk,to:fd,stage:.storageWrite){throw failure}
            }
            guard fsync(fd)==0 else{throw OperationalFailure.posix(.storageWrite,errno)}
            result.captures.append(.init(file:name,run:input.run,incident:input.incident,phase:input.phase))
        }
        return result
    }
    static func writeExport(_ data:Data,to url:URL)throws {
        try data.write(to:url,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
}

/// Produces the existing JSON/zlib payload in bounded working buffers. The
/// retained output is only the final bytes needed for a retry, in <=64KiB
/// chunks; there is no whole raw JSON, oversized destination or final copy.
enum DiagnosticPayloadStream {
    struct Result {
        let chunks:[Data],rawBytes:Int,compressed:Bool
        var bytes:Int{chunks.reduce(0){$0+$1.count}}
    }
    private final class Sink {
        static let size=64*1024
        let compressed:Bool
        private let destination=UnsafeMutablePointer<UInt8>.allocate(capacity:size)
        private var stream:compression_stream
        private var initialized=false,buffer=Data(),chunks:[Data]=[]
        private(set) var rawBytes=0
        init(compressed:Bool) {
            self.compressed=compressed
            stream=compression_stream(dst_ptr:destination,dst_size:Self.size,src_ptr:UnsafePointer(destination),src_size:0,state:nil)
            if compressed {
                initialized=compression_stream_init(&stream,COMPRESSION_STREAM_ENCODE,COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR
            }
            buffer.reserveCapacity(Self.size)
        }
        deinit{if initialized{compression_stream_destroy(&stream)};destination.deallocate()}
        func append(_ data:Data)throws {
            guard data.count<=DiagnosticSharedStore.maximumFileBytes-rawBytes else{throw DiagnosticPackedError.oversized}
            rawBytes+=data.count
            try data.withUnsafeBytes{source in
                var offset=0
                while offset<source.count {
                    let count=min(Self.size-buffer.count,source.count-offset)
                    buffer.append(contentsOf:source[offset..<offset+count]);offset+=count
                    if buffer.count==Self.size{try flush(final:false)}
                }
            }
        }
        private func flush(final:Bool)throws {
            if !compressed {
                if !buffer.isEmpty{chunks.append(buffer);buffer=Data();buffer.reserveCapacity(Self.size)}
                return
            }
            guard initialized else{throw DiagnosticPackedError.invalid}
            try buffer.withUnsafeBytes{source in
                stream.src_ptr=source.bindMemory(to:UInt8.self).baseAddress ?? UnsafePointer(destination)
                stream.src_size=source.count
                repeat {
                    stream.dst_ptr=destination;stream.dst_size=Self.size
                    let previous=stream.src_size
                    let status=compression_stream_process(&stream,final ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue):0)
                    guard status != COMPRESSION_STATUS_ERROR else{throw DiagnosticPackedError.invalid}
                    let count=Self.size-stream.dst_size
                    if count>0{chunks.append(Data(bytes:destination,count:count))}
                    if status==COMPRESSION_STATUS_END {
                        guard final,stream.src_size==0 else{throw DiagnosticPackedError.invalid};break
                    }
                    guard previous != stream.src_size || count>0 || (!final && stream.src_size==0) else{throw DiagnosticPackedError.invalid}
                }while final || stream.src_size>0
            }
            buffer.removeAll(keepingCapacity:true)
        }
        func finish()throws->Result {
            try flush(final:true)
            return Result(chunks:chunks,rawBytes:rawBytes,compressed:compressed)
        }
    }
    static func encode(fields:[String],frames:[DiagnosticPackedFrame],changes:[DiagnosticJSON.Change])throws->Result {
        func build(_ compressed:Bool)throws->Result {
            let sink=Sink(compressed:compressed),encoder=JSONEncoder()
            encoder.outputFormatting=[.sortedKeys]
            func token(_ value:String)throws{try sink.append(Data(value.utf8))}
            // Strings can be long metadata values; escape bytes without a
            // second complete encoded string allocation.
            func string(_ value:String)throws {
                try token("\"");var escaped=Data();escaped.reserveCapacity(Sink.size)
                let hex=Array("0123456789abcdef".utf8)
                for byte in value.utf8 {
                    switch byte {
                    case 34,47,92:escaped.append(92);escaped.append(byte)
                    case 8:escaped.append(contentsOf:[92,98])
                    case 9:escaped.append(contentsOf:[92,116])
                    case 10:escaped.append(contentsOf:[92,110])
                    case 12:escaped.append(contentsOf:[92,102])
                    case 13:escaped.append(contentsOf:[92,114])
                    case 0...31:escaped.append(contentsOf:[92,117,48,48,hex[Int(byte>>4)],hex[Int(byte&15)]])
                    default:escaped.append(byte)
                    }
                    if escaped.count>=Sink.size-6{try sink.append(escaped);escaped.removeAll(keepingCapacity:true)}
                }
                try sink.append(escaped);try token("\"")
            }
            func json(_ value:DiagnosticJSON,_ depth:Int=0)throws {
                guard depth<=512 else{throw DiagnosticPackedError.invalid}
                switch value {
                case .null:try token("null")
                case .bool(let v):try token(v ? "true":"false")
                case .integer(let v):try token(String(v))
                case .real(let v):try sink.append(encoder.encode(v))
                case .string(let v):try string(v)
                case .array(let values):
                    try token("[")
                    for (i,v) in values.enumerated(){if i>0{try token(",")};try json(v,depth+1)}
                    try token("]")
                case .object(let values):
                    try token("{")
                    for (i,key) in values.keys.sorted().enumerated(){if i>0{try token(",")};try string(key);try token(":");try json(values[key]!,depth+1)}
                    try token("}")
                }
            }
            func strings(_ values:[String])throws {
                try token("[");for (i,value) in values.enumerated(){if i>0{try token(",")};try string(value)};try token("]")
            }
            try token("{\"changes\":[")
            for (i,change) in changes.enumerated(){
                if i>0{try token(",")};try token("{\"path\":");try strings(change.path)
                if let value=change.value{try token(",\"value\":");try json(value)}
                try token("}")
            }
            try token("],\"fields\":");try strings(fields);try token(",\"frames\":[")
            for (i,frame) in frames.enumerated(){
                if i>0{try token(",")}
                // A packet is bounded to 64KiB by the packed codec. Retain the
                // exact Codable fields/base64 encoding of the existing format.
                try autoreleasepool{try sink.append(encoder.encode(frame))}
            }
            try token("]}");return try sink.finish()
        }
        var compressed:Result?=try build(true)
        if compressed!.bytes<compressed!.rawBytes{return compressed!}
        // Rare incompressible payload: discard compressed output before a
        // second in-memory pass. Never spool raw JSON to disk.
        compressed=nil;return try build(false)
    }
}

// Errors, ordinary incident facts, and termination records have independent
// queues, descriptors and age retention. A blocked ordinary writer cannot hold
// the termination writer. The flush deadline bounds the caller, not the kernel.
final class DiagnosticCriticalJournal {
    typealias Context=DiagnosticCriticalLane.Context
    typealias Event=DiagnosticCriticalLane.Event
    typealias Header=DiagnosticCriticalLane.Header
    typealias Decoded=DiagnosticCriticalLane.Decoded
    typealias Status=DiagnosticCriticalLane.Status
    static let maximumSegmentBytes=DiagnosticCriticalLane.maximumSegmentBytes
    static let laneDirectories=["CriticalErrors-v3","CriticalObservations-v3","CriticalTerminal-v3"]
    private let errors:DiagnosticCriticalLane,observations:DiagnosticCriticalLane,terminal:DiagnosticCriticalLane
    private let lock=NSLock(),run=UUID().uuidString
    private var sequence=0
    private let wallClock:()->Double
    let directory:URL
    init(directory:URL,clock:@escaping ()->Double={ProcessInfo.processInfo.systemUptime},
         segmentBytes:Int=maximumSegmentBytes,preserve:Bool=false,wallClock:@escaping ()->Double={Date().timeIntervalSince1970},
         space:DiagnosticSpaceGuard?=nil,writer:@escaping OperationalIO.Write={Darwin.write($0,$1,$2)}) {
        self.wallClock=wallClock;self.directory=directory.standardizedFileURL
        errors=DiagnosticCriticalLane(directory:directory.appendingPathComponent(Self.laneDirectories[0]),clock:clock,segmentBytes:segmentBytes,lane:"errors",preserve:preserve,wallClock:wallClock,space:space,writer:writer)
        observations=DiagnosticCriticalLane(directory:directory.appendingPathComponent(Self.laneDirectories[1]),clock:clock,segmentBytes:segmentBytes,lane:"observations",preserve:preserve,wallClock:wallClock,space:space,writer:writer)
        terminal=DiagnosticCriticalLane(directory:directory.appendingPathComponent(Self.laneDirectories[2]),clock:clock,segmentBytes:segmentBytes,lane:"terminal",preserve:preserve,wallClock:wallClock,space:space,writer:writer)
    }
    func record(_ failure:OperationalFailure,context:Context?=nil,observation:Bool=false) {
        lock.lock();sequence+=1;let id=sequence;lock.unlock()
        record(Event(run:run,sequence:id,milliseconds:Int64(wallClock()*1000),failure:failure,context:context),observation:observation)
    }
    @discardableResult func record(_ event:Event,observation:Bool=false)->Bool {
        if event.failure.stage == .termination{return terminal.record(event)}
        else if observation{return observations.record(event,observation:true)}
        else{return errors.record(event)}
    }
    @discardableResult func flush(timeout:Double=0.25,retryNow:Bool=false)->Bool {
        let deadline=ProcessInfo.processInfo.systemUptime+max(0,timeout)
        var success=true
        for lane in [terminal,errors,observations]{let result=lane.flush(timeout:max(0,deadline-ProcessInfo.processInfo.systemUptime),retryNow:retryNow);success=result && success}
        return success
    }
    func status()->Status {
        let a=errors.status(),b=observations.status(),c=terminal.status(),all=[a,b,c]
        return Status(pendingErrors:a.pendingErrors+c.pendingErrors,pendingObservations:b.pendingObservations,
            droppedErrors:a.droppedErrors+c.droppedErrors,droppedObservations:b.droppedObservations,
            writeFailures:all.reduce(0){$0+$1.writeFailures},lastErrno:all.last{$0.lastErrno != 0}?.lastErrno ?? 0,
            lastPolicy:all.last{$0.lastPolicy != 0}?.lastPolicy ?? 0,writtenBytes:all.reduce(0){$0+$1.writtenBytes},rotations:all.reduce(0){$0+$1.rotations})
    }
    func storageIssues()->[DiagnosticStorageIssue] {
        [errors.storageIssue(component:.criticalErrors),observations.storageIssue(component:.observations),terminal.storageIssue(component:.termination)].compactMap{$0}
    }
    func pendingExport()throws->[(String,Data,Int)] {
        try [errors,observations,terminal].compactMap{try $0.pendingExport()}
    }
    static func decode(_ data:Data)->Decoded? {DiagnosticCriticalLane.decode(data)}
    static func exportedName(_ name:String)->Bool {
        DiagnosticCriticalLane.validName("."+name)
    }
    static func forEachFile(_ dir:Int32,_ body:(String,Data)throws->Void)throws {
        for name in laneDirectories {
            let fd=openat(dir,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            if fd<0{if errno==ENOENT{continue};throw DiagnosticLogExport.Failure.unavailable};defer{close(fd)}
            var info=stat();guard fstat(fd,&info)==0,info.st_uid==getuid(),info.st_mode&0o077==0 else{throw DiagnosticLogExport.Failure.unavailable}
            try DiagnosticCriticalLane.forEachFile(fd,body)
        }
    }
    static func readFiles(_ dir:Int32)throws->[(String,Data)] {
        var files:[(String,Data)]=[]
        try forEachFile(dir){files.append(($0,$1))};return files
    }
}

extension DiagnosticSharedStore.Input {
    init(metadata: DiagnosticJSON, frames: [DiagnosticPackedFrame], run: String, incident: Int,
         phase: Int, trigger: Int, milliseconds: Int64, lease: DiagnosticCaptureLease? = nil,
         completion: ((Bool) -> Void)? = nil) {
        self.init(metadata: metadata, frames: .packed(frames), run: run, incident: incident,
                  phase: phase, trigger: trigger, milliseconds: milliseconds, lease: lease,
                  completion: completion)
    }
}
