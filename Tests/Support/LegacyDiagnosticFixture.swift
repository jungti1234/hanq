import Foundation
import Carbon
import CryptoKit
import Darwin

// Build 312 writer, linked only into tests that create original-format records.
final class LegacyFixtureStore {
    enum Result:Int,Equatable {case saved=1,limit,retired,unavailable}
    // Fixed numeric state: no paths, input content, keys or arbitrary messages.
    // Accessed exclusively by the serial writer; never by input callbacks.
    struct Status:Codable {
        var maximumAutomaticFiles:Int,maximumAutomaticBytes:Int
        var maximumManualBytes:Int?,manualFiles:Int?,manualBytes:Int?
        var automaticFiles=0,automaticBytes=0
        var attempts=0,saved=0,limited=0,retired=0,unavailable=0,encodingFailures=0
        var evictedGroups=0,evictedFiles=0,evictedBytes=0
        var lastIncident=0,lastPhase=0,lastAutomatic=false,lastResult=0,lastFailureStage=0,lastErrno=0
        var lastWriteMicros=0,maxWriteMicros=0,writeTimingClipped=0,statusWriteFailures=0
    }
    struct StatusDocument:Encodable {
        let schema=1
        let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "test"
        let status:Status
    }
    struct Usage:Equatable {let files:Int;let bytes:Int}
    private struct File {
        let name:String;let phase:Int;let identity:stat
        let digest:String?
        init(name:String,phase:Int,identity:stat,digest:String?=nil){
            self.name=name;self.phase=phase;self.identity=identity;self.digest=digest
        }
        var bytes:Int{Int(identity.st_size)}
    }
    private struct Group {let incident:Int;var files:[File];var key:String=""}
    private let directory:URL,policy:DiagnosticLogRetentionPolicy
    private let archiveDirectory:URL?
    private var directoryIdentity:stat?
    private var groups:[Group]=[]
    private var manualGroups:[Group]=[]
    private var latestAutomatic=0
    private var latestManual=0
    private(set) var status:Status
    private var statusName=".storage-"+UUID().uuidString+".status"
    private var statusFile:File?
    private var failureStage=0,failureErrno:Int32=0
    private func failed(_ stage:Int,_ code:Int32=0)->Result {failureStage=stage;failureErrno=code;return .unavailable}
    var usage:Usage {Usage(files:groups.reduce(0){$0+$1.files.count},bytes:groups.reduce(0){$0+$1.files.reduce(0){$0+$1.bytes}})}
    var manualUsage:Usage {Usage(files:manualGroups.reduce(0){$0+$1.files.count},bytes:manualGroups.reduce(0){$0+$1.files.reduce(0){$0+$1.bytes}})}
    private(set) var lastResult:Result?
    init(directory:URL,policy:DiagnosticLogRetentionPolicy,persistentOwnership:Bool=false,archiveDirectory:URL?=nil){
        self.directory=directory;self.policy=policy;self.persistentOwnership=persistentOwnership
        self.archiveDirectory=archiveDirectory
        status=Status(maximumAutomaticFiles:policy.maximumAutomaticFiles,maximumAutomaticBytes:policy.maximumAutomaticBytes)
        status.maximumManualBytes=policy.maximumManualBytes;status.manualFiles=0;status.manualBytes=0
    }

    // Device numbers and ctime are useful within one boot, not durable identity.
    // Schema 3 also binds the volume, creation times and exact stored bytes.
    private struct Record:Codable {
        let incident:Int,name:String,phase:Int,device:Int64,inode:UInt64,size:Int64
        let mtime:Int64,mtimeNanos:Int64,ctime:Int64,ctimeNanos:Int64
        var manualKey:String?=nil
        var birth:Int64?=nil,birthNanos:Int64?=nil,digest:String?=nil
        init(_ file:File,incident:Int,manualKey:String?=nil){
            self.manualKey=manualKey
            self.incident=incident;name=file.name;phase=file.phase
            let s=file.identity;device=Int64(s.st_dev);inode=s.st_ino;size=s.st_size
            mtime=Int64(s.st_mtimespec.tv_sec);mtimeNanos=Int64(s.st_mtimespec.tv_nsec)
            ctime=Int64(s.st_ctimespec.tv_sec);ctimeNanos=Int64(s.st_ctimespec.tv_nsec)
            birth=Int64(s.st_birthtimespec.tv_sec);birthNanos=Int64(s.st_birthtimespec.tv_nsec);digest=file.digest
        }
        func matches(_ s:stat)->Bool {
            device==Int64(s.st_dev) && inode==s.st_ino && size==s.st_size &&
            mtime==s.st_mtimespec.tv_sec && mtimeNanos==s.st_mtimespec.tv_nsec &&
            ctime==s.st_ctimespec.tv_sec && ctimeNanos==s.st_ctimespec.tv_nsec &&
            s.st_mode&S_IFMT==S_IFREG && s.st_uid==getuid() && s.st_mode&0o077==0
        }
        func matchesPersistent(_ s:stat)->Bool {
            inode==s.st_ino && size==s.st_size &&
            mtime==s.st_mtimespec.tv_sec && mtimeNanos==s.st_mtimespec.tv_nsec &&
            birth==Int64(s.st_birthtimespec.tv_sec) && birthNanos==Int64(s.st_birthtimespec.tv_nsec) &&
            s.st_mode&S_IFMT==S_IFREG && s.st_uid==getuid() && s.st_mode&0o077==0
        }
        // This check only authorizes preserving a whole legacy directory. It
        // never authorizes adopting, replacing or pruning an individual file.
        func matchesLegacyRemount(_ s:stat)->Bool {
            inode==s.st_ino && size==s.st_size &&
            mtime==s.st_mtimespec.tv_sec && mtimeNanos==s.st_mtimespec.tv_nsec &&
            s.st_mode&S_IFMT==S_IFREG && s.st_uid==getuid() && s.st_mode&0o077==0
        }
    }
    private struct Ownership:Codable {
        let schema:Int,device:Int64,inode:UInt64,lastIncident:Int
        let statusName:String,status:Status,files:[Record],statusFile:Record?
        var manualFiles:[Record]?=nil
        var volumeUUID:String?=nil,bootUUID:String?=nil
        var birth:Int64?=nil,birthNanos:Int64?=nil
    }
    private let persistentOwnership:Bool
    private var ownershipPrepared=false,ownershipHealthy=true
    private let ownershipName=".automatic-ownership-v1.index"
    private var ownershipFile:File?
    private var volumeUUID:String?
    private(set) var legacyArchive:URL?
    private static let bootUUID:String? = {
        var bytes=[CChar](repeating:0,count:128),size=128
        guard sysctlbyname("kern.bootsessionuuid",&bytes,&size,nil,0)==0,
              let uuid=UUID(uuidString:String(cString:bytes)) else{return nil}
        return uuid.uuidString
    }()
    private func prepareVolume(_ dir:Int32)->Bool {
        if volumeUUID != nil{return true}
        guard let raw=try? directory.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString,
              let uuid=UUID(uuidString:raw),Self.bootUUID != nil else{return false}
        var current=stat(),path=stat()
        guard fstat(dir,&current)==0,lstat(directory.path,&path)==0,
              current.st_dev==path.st_dev,current.st_ino==path.st_ino else{return false}
        volumeUUID=uuid.uuidString;return true
    }
    private func verifiedFile(_ entry:Record,_ dir:Int32,schema:Int,sameBoot:Bool)->File? {
        let fd=openat(dir,entry.name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{return nil};defer{close(fd)}
        var before=stat(),after=stat()
        guard fstat(fd,&before)==0,before.st_size>=0,before.st_size<=16*1024*1024,
              schema==3 ? entry.matchesPersistent(before):entry.matches(before),
              schema != 3 || !sameBoot || entry.matches(before),
              let data=try? FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:Int(before.st_size)+1),
              data.count==before.st_size,fstat(fd,&after)==0,matches(before,after) else{return nil}
        let digest=Self.digest(data)
        guard schema != 3 || entry.digest==digest else{return nil}
        return File(name:entry.name,phase:entry.phase,identity:after,digest:digest)
    }
    private static func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
    private(set) var lastCaptureIncident=0
    func prepareOwnership(){
        guard persistentOwnership,!ownershipPrepared else{return}
        ownershipPrepared=true;ownershipHealthy=false
        guard let dir=openDirectory() else{return};defer{close(dir)}
        guard prepareVolume(dir) else{return}
        var info=stat()
        if fstatat(dir,ownershipName,&info,AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno==ENOENT else{return}
            let names=(try? FileManager.default.contentsOfDirectory(atPath:directory.path)) ?? []
            guard !names.contains(where:{$0.hasPrefix("incident-") || $0.hasPrefix(".storage-")}) else{return}
            ownershipHealthy=persistOwnership(dir);return
        }
        let fd=openat(dir,ownershipName,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{return};defer{close(fd)}
        guard fstat(fd,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_uid==getuid(),info.st_mode&0o077==0,
              info.st_size>0,info.st_size<=8*1024*1024,
              let data=try? FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:8*1024*1024+1),
              let index=try? JSONDecoder().decode(Ownership.self,from:data),(1...3).contains(index.schema),
              let identity=directoryIdentity,index.inode==identity.st_ino,
              index.status.maximumAutomaticFiles>0,index.status.maximumAutomaticBytes>0,
              index.files.count<=index.status.maximumAutomaticFiles,index.lastIncident>=0,
              validStatusName(index.statusName),validAttemptCounts(index.status) else{return}
        if index.schema<3,index.device != Int64(identity.st_dev) {
            if preserveLegacyRemount(index,info,dir) {
                directoryIdentity=nil;volumeUUID=nil;ownershipPrepared=false
                prepareOwnership()
            }
            return
        }
        let sameBoot=index.bootUUID==Self.bootUUID
        if index.schema==3 {
            guard index.volumeUUID==volumeUUID,let boot=index.bootUUID,UUID(uuidString:boot) != nil,
                  index.birth==Int64(identity.st_birthtimespec.tv_sec),index.birthNanos==Int64(identity.st_birthtimespec.tv_nsec),
                  !sameBoot || index.device==Int64(identity.st_dev) else{return}
        }else{guard index.device==Int64(identity.st_dev) else{return}}
        var restored:[Int:[File]]=[:],names=Set<String>(),total=0
        for entry in index.files {
            guard entry.incident>0,entry.incident<=index.lastIncident,(0...1).contains(entry.phase),
                  validCaptureName(entry.name,incident:entry.incident,phase:entry.phase),names.insert(entry.name).inserted else{return}
            guard let file=verifiedFile(entry,dir,schema:index.schema,sameBoot:sameBoot),
                  file.bytes<=index.status.maximumAutomaticBytes-total else{return}
            total+=file.bytes
            restored[entry.incident,default:[]].append(file)
        }
        guard restored.values.allSatisfy({validPair($0)}),index.status.automaticFiles==index.files.count,index.status.automaticBytes==total else{return}
        var restoredManual:[String:Group]=[:]
        for entry in index.manualFiles ?? [] {
            guard index.schema>=2,let key=entry.manualKey,!key.isEmpty,entry.incident>0,entry.incident<=index.lastIncident,
                  validCaptureName(entry.name,incident:entry.incident,phase:entry.phase),names.insert(entry.name).inserted else{return}
            guard let file=verifiedFile(entry,dir,schema:index.schema,sameBoot:sameBoot) else{return}
            if let previous=restoredManual[key],previous.incident != entry.incident{return}
            if restoredManual[key]==nil{restoredManual[key]=Group(incident:entry.incident,files:[],key:key)}
            restoredManual[key]!.files.append(file)
        }
        var previousStatus:File?
        if let entry=index.statusFile {
            guard entry.name==index.statusName,entry.size<=16*1024,
                  let file=verifiedFile(entry,dir,schema:index.schema,sameBoot:sameBoot) else{return}
            previousStatus=file
        }else{
            var current=stat()
            guard fstatat(dir,index.statusName,&current,AT_SYMLINK_NOFOLLOW) != 0,errno==ENOENT else{return}
        }
        guard let diskNames=try? FileManager.default.contentsOfDirectory(atPath:directory.path) else{return}
        var last=index.lastIncident
        for name in diskNames.sorted() where name.hasPrefix("incident-") && !names.contains(name) {
            // Only the previous, verified index authorizes this one-time upgrade
            // of valid private manual captures. Unknown/orphan evidence blocks growth.
            guard index.schema==1,let legacy=readLegacyManual(name,dir) else{return}
            if restoredManual[legacy.key]==nil{restoredManual[legacy.key]=Group(incident:legacy.incident,files:[],key:legacy.key)}
            restoredManual[legacy.key]!.files.append(legacy.file);last=max(last,legacy.incident)
        }
        guard restoredManual.values.allSatisfy({validPair($0.files)}) else{return}
        let manualTotal=restoredManual.values.reduce(0){$0+$1.files.reduce(0){$0+$1.bytes}}
        if index.schema>=2 {
            guard index.status.manualFiles==index.manualFiles?.count,index.status.manualBytes==manualTotal,
                  let limit=index.status.maximumManualBytes,limit>0,manualTotal<=limit else{return}
        }
        groups=restored.keys.sorted().map{Group(incident:$0,files:restored[$0]!.sorted{$0.phase<$1.phase})}
        manualGroups=restoredManual.values.sorted{left,right in
            func first(_ group:Group)->(Int,Int){
                group.files.map{(Int($0.identity.st_mtimespec.tv_sec),Int($0.identity.st_mtimespec.tv_nsec))}.min(by:{$0<$1}) ?? (0,0)
            }
            let l=first(left),r=first(right)
            return l==r ? left.key<right.key:l<r
        }
        latestAutomatic=index.lastIncident;latestManual=last;lastCaptureIncident=last;status=index.status
        status.maximumAutomaticFiles=policy.maximumAutomaticFiles;status.maximumAutomaticBytes=policy.maximumAutomaticBytes
        status.maximumManualBytes=policy.maximumManualBytes
        statusName=index.statusName;statusFile=previousStatus;ownershipFile=File(name:ownershipName,phase:0,identity:info)
        // Lowered limits and legacy manual data rotate before accepting new files.
        guard trimRestored(dir) else{return}
        updateUsage()
        guard writeStatus(),persistOwnership(dir) else{return}
        ownershipHealthy=true
    }
    // Legacy indexes contain neither a volume UUID nor content fingerprints.
    // After a remount they cannot prove ownership. Preserve the entire private
    // namespace with an exclusive, same-volume rename; never weaken the checks
    // used for resuming/deleting managed records. No legacy bytes are rewritten.
    private func preserveLegacyRemount(_ index:Ownership,_ indexIdentity:stat,_ dir:Int32)->Bool {
        let records=index.files+(index.manualFiles ?? [])
        var names=Set<String>(),pairs:[String:[Int]]=[:]
        for entry in records {
            guard entry.device==index.device,entry.incident>0,entry.incident<=index.lastIncident,
                  validCaptureName(entry.name,incident:entry.incident,phase:entry.phase),names.insert(entry.name).inserted else{return false}
            let manual=entry.manualKey
            guard manual==nil || (index.schema==2 && !manual!.isEmpty) else{return false}
            pairs[manual ?? "automatic:\(entry.incident)",default:[]].append(entry.phase)
            var current=stat()
            guard fstatat(dir,entry.name,&current,AT_SYMLINK_NOFOLLOW)==0,entry.matchesLegacyRemount(current) else{return false}
        }
        guard pairs.values.allSatisfy({$0.count<=2 && $0.contains(0) && Set($0).count==$0.count}) else{return false}
        if let entry=index.statusFile {
            var current=stat()
            guard entry.name==index.statusName,entry.device==index.device,entry.size<=16*1024,
                  fstatat(dir,entry.name,&current,AT_SYMLINK_NOFOLLOW)==0,entry.matchesLegacyRemount(current) else{return false}
        }else{
            var current=stat()
            guard fstatat(dir,index.statusName,&current,AT_SYMLINK_NOFOLLOW) != 0,errno==ENOENT else{return false}
        }
        let parentURL=directory.deletingLastPathComponent(),base=directory.lastPathComponent
        guard base != "InvestigationArchives",base != ".",base != ".." else{return false}
        let parent=open(parentURL.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard parent>=0 else{return false};defer{close(parent)}
        var info=stat()
        guard fstat(parent,&info)==0,info.st_uid==getuid(),info.st_mode&0o077==0 else{return false}
        if mkdirat(parent,"InvestigationArchives",S_IRWXU) != 0,errno != EEXIST{return false}
        let archive=openat(parent,"InvestigationArchives",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard archive>=0 else{return false};defer{close(archive)}
        guard let identity=directoryIdentity,fstat(archive,&info)==0,info.st_uid==getuid(),info.st_mode&0o077==0,
              info.st_dev==identity.st_dev,info.st_ino != identity.st_ino,
              fstatat(parent,base,&info,AT_SYMLINK_NOFOLLOW)==0,
              info.st_dev==identity.st_dev,info.st_ino==identity.st_ino,
              fstatat(dir,ownershipName,&info,AT_SYMLINK_NOFOLLOW)==0,matches(indexIdentity,info) else{return false}
        let name="Legacy-"+base+"-"+UUID().uuidString
        guard renameatx_np(parent,base,archive,name,UInt32(RENAME_EXCL))==0 else{return false}
        guard fsync(archive)==0,fsync(parent)==0 else{return false}
        legacyArchive=parentURL.appendingPathComponent("InvestigationArchives").appendingPathComponent(name)
        return true
    }
    private func validCaptureName(_ name:String,incident:Int,phase:Int)->Bool {
        let prefix="incident-\(incident)-\(phase)-"
        return (0...1).contains(phase) && name.hasPrefix(prefix) && name.hasSuffix(".json") &&
            UUID(uuidString:String(name.dropFirst(prefix.count).dropLast(5))) != nil
    }
    private func validPair(_ files:[File])->Bool {
        !files.isEmpty && files.count<=2 && Set(files.map{$0.phase}).count==files.count && files.contains{$0.phase==0}
    }
    private func readLegacyManual(_ name:String,_ dir:Int32)->(key:String,incident:Int,file:File)? {
        let fd=openat(dir,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{return nil};defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_uid==getuid(),info.st_mode&0o077==0,
              info.st_size>0,info.st_size<=16*1024*1024,
              let data=try? FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:16*1024*1024+1) else{return nil}
        struct Header:Decodable {let schema:Int,trigger:Int,runID:String,incident:Int,phase:Int}
        guard let header=try? JSONDecoder().decode(Header.self,from:data),header.schema==1,header.trigger==1,
              UUID(uuidString:header.runID) != nil,header.incident>0,validCaptureName(name,incident:header.incident,phase:header.phase) else{return nil}
        var after=stat()
        guard fstat(fd,&after)==0,matches(info,after) else{return nil}
        return (header.runID+":\(header.incident)",header.incident,File(name:name,phase:header.phase,identity:info,digest:Self.digest(data)))
    }
    private func updateUsage(){
        status.automaticFiles=usage.files;status.automaticBytes=usage.bytes
        status.manualFiles=manualUsage.files;status.manualBytes=manualUsage.bytes
    }
    private func trimRestored(_ dir:Int32)->Bool {
        while usage.files>policy.maximumAutomaticFiles || usage.bytes>policy.maximumAutomaticBytes {
            guard let group=groups.first,removeGroup(group,manual:false,dir:dir) else{return false}
        }
        while manualUsage.bytes>policy.maximumManualBytes {
            guard let group=manualGroups.first,removeGroup(group,manual:true,dir:dir) else{return false}
        }
        return true
    }
    private func removeGroup(_ group:Group,manual:Bool,dir:Int32)->Bool {
        guard group.files.allSatisfy({owned($0,dir)}) else{_ = failed(3);return false}
        if let archiveDirectory {
            do{try archive(group.files,from:dir,to:archiveDirectory)}
            catch{_ = failed(5);return false}
        }
        for file in group.files {
            guard owned(file,dir),unlinkat(dir,file.name,0)==0 else{_ = failed(5,errno);return false}
            status.evictedFiles+=1;status.evictedBytes+=file.bytes
            if manual {
                if let i=manualGroups.firstIndex(where:{$0.key==group.key}){manualGroups[i].files.removeAll{$0.name==file.name}}
            }else{
                if let i=groups.firstIndex(where:{$0.incident==group.incident}){groups[i].files.removeAll{$0.name==file.name}}
            }
        }
        groups.removeAll{$0.files.isEmpty};manualGroups.removeAll{$0.files.isEmpty};status.evictedGroups+=1
        return true
    }
    // Investigation opt-in: content-addressed evidence lives outside rotation.
    // Every file and its manifest are durable before any source is unlinked.
    private func archive(_ files:[File],from source:Int32,to destination:URL)throws {
        let fm=FileManager.default
        if !fm.fileExists(atPath:destination.path){try fm.createDirectory(at:destination,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
        let target=open(destination.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard target>=0 else{throw DiagnosticLogExport.Failure.unavailable};defer{close(target)}
        var info=stat()
        guard fstat(target,&info)==0,info.st_uid==getuid(),info.st_mode&0o077==0,
              directoryIdentity.map({$0.st_dev != info.st_dev || $0.st_ino != info.st_ino}) ?? false else{throw DiagnosticLogExport.Failure.unavailable}
        struct Entry:Encodable {let originalName:String,sha256:String,bytes:Int}
        var entries:[Entry]=[]
        for file in files {
            let fd=openat(source,file.name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
            guard fd>=0 else{throw DiagnosticLogExport.Failure.unavailable};defer{close(fd)}
            guard fstat(fd,&info)==0,matches(file.identity,info),
                  let data=try FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:file.bytes+1),data.count==file.bytes,
                  fstat(fd,&info)==0,matches(file.identity,info) else{throw DiagnosticLogExport.Failure.unavailable}
            let digest=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
            let name=digest+".json"
            let prior=openat(target,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
            if prior>=0 {
                defer{close(prior)}
                guard fstat(prior,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_uid==getuid(),info.st_mode&0o077==0,
                      let existing=try FileHandle(fileDescriptor:prior,closeOnDealloc:false).read(upToCount:data.count+1),existing==data else{throw DiagnosticLogExport.Failure.unavailable}
            }else{
                guard errno==ENOENT else{throw DiagnosticLogExport.Failure.unavailable}
                try publishArchive(data,name:name,dir:target)
            }
            entries.append(Entry(originalName:file.name,sha256:digest,bytes:data.count))
        }
        try publishArchive(JSONEncoder().encode(entries),name:"manifest-"+UUID().uuidString+".json",dir:target)
    }
    private func publishArchive(_ data:Data,name:String,dir:Int32)throws {
        let temporary=".partial-"+UUID().uuidString
        let fd=openat(dir,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd>=0 else{throw DiagnosticLogExport.Failure.unavailable}
        defer{close(fd);unlinkat(dir,temporary,0)}
        guard writeAll(data,fd),fsync(fd)==0,linkat(dir,temporary,dir,name,0)==0,fsync(dir)==0 else{throw DiagnosticLogExport.Failure.unavailable}
    }
    private func validAttemptCounts(_ status:Status)->Bool {
        var remaining=status.attempts
        for count in [status.saved,status.limited,status.retired,status.unavailable,status.encodingFailures] {
            guard count>=0,count<=remaining else{return false};remaining-=count
        }
        return remaining==0
    }
    private func validStatusName(_ name:String)->Bool {
        name.hasPrefix(".storage-") && name.hasSuffix(".status") && UUID(uuidString:String(name.dropFirst(9).dropLast(7))) != nil
    }
    private func persistOwnership(_ dir:Int32)->Bool {
        guard let identity=directoryIdentity,prepareVolume(dir) else{return false}
        let index=Ownership(schema:3,device:Int64(identity.st_dev),inode:identity.st_ino,lastIncident:lastCaptureIncident,
            statusName:statusName,status:status,files:groups.flatMap{group in group.files.map{Record($0,incident:group.incident)}},
            statusFile:statusFile.map{Record($0,incident:0)},manualFiles:manualGroups.flatMap{group in group.files.map{Record($0,incident:group.incident,manualKey:group.key)}},
            volumeUUID:volumeUUID,bootUUID:Self.bootUUID,birth:Int64(identity.st_birthtimespec.tv_sec),birthNanos:Int64(identity.st_birthtimespec.tv_nsec))
        guard let data=try? JSONEncoder().encode(index),data.count<=8*1024*1024 else{return false}
        if let old=ownershipFile, !owned(old,dir){return false}
        let temporary=".partial-"+UUID().uuidString
        let fd=openat(dir,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd>=0 else{return false};defer{close(fd);unlinkat(dir,temporary,0)}
        guard writeAll(data,fd) else{return false}
        if let old=ownershipFile {
            guard owned(old,dir),renameat(dir,temporary,dir,ownershipName)==0 else{return false}
        }else{guard linkat(dir,temporary,dir,ownershipName,0)==0,unlinkat(dir,temporary,0)==0 else{return false}}
        var info=stat();guard fstat(fd,&info)==0 else{return false}
        ownershipFile=File(name:ownershipName,phase:0,identity:info);return true
    }

    @discardableResult func save(_ data:Data,incident:Int,phase:Int,automatic:Bool)->Result {
        let began=DispatchTime.now().uptimeNanoseconds
        failureStage=0;failureErrno=0
        let result=publish(data,incident:incident,phase:phase,automatic:automatic)
        lastResult=result
        finishAttempt(incident:incident,phase:phase,automatic:automatic,result:result.rawValue,began:began)
        return result
    }
    func encodingFailed(incident:Int,phase:Int,automatic:Bool){
        prepareOwnership()
        failureStage=6;failureErrno=0
        finishAttempt(incident:incident,phase:phase,automatic:automatic,result:5,began:DispatchTime.now().uptimeNanoseconds)
    }
    private func finishAttempt(incident:Int,phase:Int,automatic:Bool,result:Int,began:UInt64){
        lastCaptureIncident=max(lastCaptureIncident,incident)
        status.attempts+=1
        switch result {
        case 1:status.saved+=1
        case 2:status.limited+=1
        case 3:status.retired+=1
        case 4:status.unavailable+=1
        default:status.encodingFailures+=1
        }
        updateUsage()
        status.lastIncident=incident;status.lastPhase=phase;status.lastAutomatic=automatic
        status.lastResult=result;status.lastFailureStage=failureStage;status.lastErrno=Int(failureErrno)
        let ended=DispatchTime.now().uptimeNanoseconds,elapsed=ended>=began ? ended-began:0
        status.lastWriteMicros=Int(min(elapsed/1000,60_000_000))
        status.maxWriteMicros=max(status.maxWriteMicros,status.lastWriteMicros)
        if elapsed>60_000_000_000{status.writeTimingClipped+=1}
        let statusFailed = !writeStatus()
        if statusFailed{status.statusWriteFailures+=1}
        if persistentOwnership,ownershipHealthy {
            var ownershipFailed=false
            if let dir=openDirectory(){
                ownershipFailed = !persistOwnership(dir);close(dir)
            }else{ownershipFailed=true}
            if ownershipFailed {
                ownershipHealthy=false
                if !statusFailed{status.statusWriteFailures+=1}
            }
        }
    }
    // One <=16KiB owner-only companion per store, excluded from the automatic
    // capture budget. Atomically replaces only this instance's own status file.
    // A wholly unwritable disk cannot persist its failure: keep the last good
    // status and report the accumulated failure on the next successful write.
    private func writeStatus()->Bool {
        let previousStage=failureStage,previousErrno=failureErrno
        defer{failureStage=previousStage;failureErrno=previousErrno}
        guard let data=try? JSONEncoder().encode(StatusDocument(status:status)),data.count<=16*1024,
              let dir=openDirectory() else{return false}
        defer{close(dir)}
        if let old=statusFile {guard owned(old,dir) else{return false}}
        let temporary=".partial-"+UUID().uuidString
        let fd=openat(dir,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd>=0 else{return false}
        defer{close(fd);unlinkat(dir,temporary,0)}
        guard writeAll(data,fd) else{return false}
        if let old=statusFile {
            guard owned(old,dir),renameat(dir,temporary,dir,statusName)==0 else{return false}
        } else {
            guard linkat(dir,temporary,dir,statusName,0)==0,unlinkat(dir,temporary,0)==0 else{return false}
        }
        var info=stat();guard fstat(fd,&info)==0 else{return false}
        statusFile=File(name:statusName,phase:0,identity:info,digest:Self.digest(data))
        return true
    }
    private func writeAll(_ data:Data,_ fd:Int32)->Bool {
        data.withUnsafeBytes { bytes->Bool in
            var offset=0
            while offset<bytes.count {
                let n=Darwin.write(fd,bytes.baseAddress!.advanced(by:offset),bytes.count-offset)
                if n<0 && errno==EINTR{continue}
                guard n>0 else{return false};offset+=n
            }
            return true
        }
    }
    private func openDirectory()->Int32? {
        if persistentOwnership {
            let parent=directory.deletingLastPathComponent().path;var p=stat()
            if lstat(parent,&p) != 0 {
                guard errno==ENOENT,mkdir(parent,S_IRWXU)==0 else{_ = failed(2,errno);return nil}
            }
            guard lstat(parent,&p)==0,p.st_mode&S_IFMT==S_IFDIR,p.st_uid==getuid(),p.st_mode&0o077==0 else{_ = failed(2);return nil}
        }
        var info=stat()
        if lstat(directory.path,&info) != 0 {
            guard errno==ENOENT,directoryIdentity==nil,mkdir(directory.path,S_IRWXU)==0 else{_ = failed(2,errno);return nil}
        } else {guard (info.st_mode & S_IFMT)==S_IFDIR,info.st_uid==getuid(),(info.st_mode & 0o077)==0 else{_ = failed(2);return nil}}
        let dir=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard dir>=0 else{_ = failed(2,errno);return nil}
        guard fstat(dir,&info)==0,info.st_uid==getuid(),(info.st_mode & 0o077)==0 else{_ = failed(2,errno);close(dir);return nil}
        if let previous=directoryIdentity {
            guard previous.st_dev==info.st_dev,previous.st_ino==info.st_ino else{_ = failed(2);close(dir);return nil}
        } else {directoryIdentity=info}
        return dir
    }
    private func matches(_ left:stat,_ right:stat)->Bool {
        left.st_dev==right.st_dev && left.st_ino==right.st_ino && left.st_size==right.st_size &&
        left.st_mtimespec.tv_sec==right.st_mtimespec.tv_sec && left.st_mtimespec.tv_nsec==right.st_mtimespec.tv_nsec &&
        left.st_ctimespec.tv_sec==right.st_ctimespec.tv_sec && left.st_ctimespec.tv_nsec==right.st_ctimespec.tv_nsec &&
        (right.st_mode & S_IFMT)==S_IFREG && right.st_uid==getuid() && (right.st_mode & 0o077)==0
    }
    private func owned(_ file:File,_ fd:Int32)->Bool {
        var info=stat()
        return fstatat(fd,file.name,&info,AT_SYMLINK_NOFOLLOW)==0 && matches(file.identity,info)
    }
    func copyExportSnapshot(to destination:URL,reviewMetadata:Bool=false)throws {
        prepareOwnership()
        guard ownershipHealthy,let dir=openDirectory() else{throw DiagnosticLogExport.Failure.unavailable}
        defer{close(dir)}
        let captures=(groups+manualGroups).flatMap{$0.files}
        guard !captures.isEmpty else{throw DiagnosticLogExport.Failure.noLogs}
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        for file in captures {
            guard owned(file,dir) else{throw DiagnosticLogExport.Failure.unavailable}
            let fd=openat(dir,file.name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
            guard fd>=0 else{throw DiagnosticLogExport.Failure.unavailable}
            defer{close(fd)}
            var info=stat()
            guard fstat(fd,&info)==0,matches(file.identity,info),
                  let data=try FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:file.bytes+1),data.count==file.bytes,
                  fstat(fd,&info)==0,matches(file.identity,info) else{throw DiagnosticLogExport.Failure.unavailable}
            let path=destination.appendingPathComponent(file.name)
            try data.write(to:path,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
        }
        if let data=try? JSONEncoder().encode(StatusDocument(status:status)) {
            let path=destination.appendingPathComponent("storage-status.json")
            try data.write(to:path,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
        }
        // Local review-only ordering metadata. These are source file creation
        // times (not claimed incident times); never exported as an ownership index.
        if reviewMetadata {
            let dates=Dictionary(uniqueKeysWithValues:captures.map{($0.name,Double($0.identity.st_birthtimespec.tv_sec)+Double($0.identity.st_birthtimespec.tv_nsec)/1_000_000_000)})
            let path=destination.appendingPathComponent("review-dates.json")
            try JSONEncoder().encode(dates).write(to:path,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
        }
    }
    private func publish(_ data:Data,incident:Int,phase:Int,automatic:Bool)->Result {
        prepareOwnership()
        guard ownershipHealthy else{return failed(3)}
        guard incident>0,(0...1).contains(phase) else{return failed(1)}
        struct Header:Decodable {let runID:String}
        let run=(try? JSONDecoder().decode(Header.self,from:data).runID) ?? "current"
        let key=run+":\(incident)"
        let existing=automatic ? groups:manualGroups
        if phase==0 {
            guard incident>(automatic ? latestAutomatic:latestManual) else{return .retired}
            if automatic{latestAutomatic=incident}else{latestManual=incident}
        }else{
            guard existing.contains(where:{(automatic ? $0.incident==incident:$0.key==key) && $0.files.count==1 && $0.files[0].phase==0}) else{return .retired}
        }
        let current=existing.first(where:{automatic ? $0.incident==incident:$0.key==key})
        let limit=automatic ? policy.maximumAutomaticBytes:policy.maximumManualBytes
        let fileLimit=automatic ? policy.maximumAutomaticFiles:Int.max
        guard data.count<=limit,(current?.files.count ?? 0)<fileLimit,
              (current?.files.reduce(0){$0+$1.bytes} ?? 0)<=limit-data.count else{return .limit}
        let used=automatic ? usage:manualUsage
        var count=used.files+1,bytes=used.bytes+data.count,evictions:[Group]=[]
        for group in existing {
            if count<=fileLimit && bytes<=limit{break}
            // A delayed post never evicts a newer pre-capture.
            if group.incident>=incident{continue}
            evictions.append(group);count-=group.files.count;bytes-=group.files.reduce(0){$0+$1.bytes}
        }
        guard count<=fileLimit,bytes<=limit else{return .limit}
        guard let dir=openDirectory() else{return .unavailable};defer{close(dir)}
        guard existing.allSatisfy({$0.files.allSatisfy{owned($0,dir)}}) else{return failed(3)}
        let filename="incident-\(incident)-\(phase)-\(UUID().uuidString).json"
        let temporary=".partial-"+UUID().uuidString
        let fd=openat(dir,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd>=0 else{return failed(4,errno)}
        defer{close(fd);unlinkat(dir,temporary,0)}
        guard writeAll(data,fd),linkat(dir,temporary,dir,filename,0)==0 else{return failed(4,errno)}
        var info=stat()
        guard unlinkat(dir,temporary,0)==0,fstat(fd,&info)==0 else{unlinkat(dir,filename,0);return failed(4,errno)}
        let published=File(name:filename,phase:phase,identity:info,digest:Self.digest(data))
        for group in evictions {
            guard removeGroup(group,manual:!automatic,dir:dir) else{
                if owned(published,dir){unlinkat(dir,filename,0)}
                return failed(5,errno)
            }
        }
        if automatic {
            if let i=groups.firstIndex(where:{$0.incident==incident}){groups[i].files.append(published)}
            else{groups.append(Group(incident:incident,files:[published]))}
        }else{
            if let i=manualGroups.firstIndex(where:{$0.key==key}){manualGroups[i].files.append(published)}
            else{manualGroups.append(Group(incident:incident,files:[published],key:key))}
        }
        return .saved
    }

}

// Retired quota parameters are only used to generate historical test inputs.
struct DiagnosticLogRetentionPolicy {
    let maximumAutomaticFiles:Int
    let maximumAutomaticBytes:Int
    let maximumManualBytes:Int
    static let incidentDefault=Self(maximumAutomaticFiles:64,maximumAutomaticBytes:32*1024*1024)
    static let investigation=Self(maximumAutomaticFiles:Int.max,maximumAutomaticBytes:Int.max,maximumManualBytes:Int.max)
    init(maximumAutomaticFiles:Int,maximumAutomaticBytes:Int,maximumManualBytes:Int=16*1024*1024){
        precondition(maximumAutomaticFiles>0 && maximumAutomaticBytes>0 && maximumManualBytes>0)
        self.maximumAutomaticFiles=maximumAutomaticFiles;self.maximumAutomaticBytes=maximumAutomaticBytes;self.maximumManualBytes=maximumManualBytes
    }
}
