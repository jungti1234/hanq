#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <unistd.h>
static NSString *const abc=@"com.apple.keylayout.ABC", *const kor=@"com.apple.inputmethod.Korean.2SetKorean";
static NSString *sourceID(TISInputSourceRef s){
 return s ? (__bridge NSString *)TISGetInputSourceProperty(s,kTISPropertyInputSourceID):nil;
}
static NSString *selected(void){
 TISInputSourceRef ref=TISCopyCurrentKeyboardInputSource();
 NSString *v=sourceID(ref);if(ref)CFRelease(ref);return v;
}
@protocol HanQInputOwner
-(ProcessSerialNumber*)targetApp;
-(id)targetTSMDocument;
@end
@protocol HanQInputMenuItem
+(id<HanQInputOwner>)currentInputSourceOwner;
+(id)inputSourceWithInputSourceID:(NSString*)name andOwner:(id)o;
-(TISInputSourceRef)tisInputSource;
-(BOOL)isAvailable;
-(BOOL)isEnabled;
-(id)owner;
-(BOOL)activateForcibly:(id)sender;
@end
static BOOL abi(Class cls, SEL s,const char *key, BOOL meta){
 Method m=meta?class_getClassMethod(cls,s):class_getInstanceMethod(cls,s);
 return m && !strcmp(method_getTypeEncoding(m),key);
}
static const char *const image="/System/Library/PrivateFrameworks/TextInputMenuUI.framework/Versions/A/TextInputMenuUI";
static BOOL validClass(Class c){ return c && class_getImageName(c) && !strcmp(class_getImageName(c),image);}
static Class<HanQInputMenuItem> loadSwitcher(void){
 if(!dlopen(image,RTLD_LOCAL|RTLD_NOW))return Nil;
 Class c=NSClassFromString(@"InputSource"), o=NSClassFromString(@"InputSourceOwner");
 if (!validClass(c)||!validClass(o)||!abi(c,@selector(currentInputSourceOwner),"@16@0:8",YES)||
     !abi(c,@selector(inputSourceWithInputSourceID:andOwner:),"@32@0:8@16@24",YES)||
     !abi(o,@selector(targetApp),"^{ProcessSerialNumber=II}16@0:8",NO)||!abi(o,@selector(targetTSMDocument),"@16@0:8",NO))return Nil;
 return c;
}
static pid_t ownerPID(id<HanQInputOwner> o){
 if(object_getClass(o)!=NSClassFromString(@"InputSourceOwner"))return -1;
 ProcessSerialNumber *psn=[o targetApp];pid_t pid=0;
 if(!psn||(!psn->highLongOfPSN&&!psn->lowLongOfPSN)||GetProcessPID(psn,&pid)!=noErr||pid<=1)return -1;
 return pid;
}
static BOOL validItem(id<HanQInputMenuItem> item,id<HanQInputOwner> o,NSString *wanted){
 Class c=object_getClass(item);if(!validClass(c))return NO;
 if (!abi(c,@selector(tisInputSource),"^{__TISInputSource=}16@0:8",NO)||
     !abi(c,@selector(owner),"@16@0:8",NO)||!abi(c,@selector(isAvailable),"B16@0:8",NO)||
     !abi(c,@selector(isEnabled),"B16@0:8",NO)||!abi(c,@selector(activateForcibly:),"B24@0:8@16",NO))return NO;
 TISInputSourceRef ref=[item tisInputSource];
 return ref && [item owner]==o && [wanted isEqual:sourceID(ref)] &&
  TISGetInputSourceProperty(ref,kTISPropertyInputSourceIsSelectCapable)==kCFBooleanTrue &&
  TISGetInputSourceProperty(ref,kTISPropertyInputSourceIsEnabled)==kCFBooleanTrue &&
  [item isAvailable] && [item isEnabled];
}

static id fetch(NSString *to){
 NSDictionary *query=@{(__bridge NSString*)kTISPropertyInputSourceID:to,(__bridge NSString*)kTISPropertyInputSourceIsEnabled:@YES,(__bridge NSString*)kTISPropertyInputSourceIsSelectCapable:@YES};
 NSArray *a=CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)query,false));
 if(a.count!=1)return nil;
 id ref=a.firstObject;
 return [sourceID((__bridge TISInputSourceRef)ref)isEqual:to]?ref:nil;
}

// Main thread only. All PID/field/selection proofs remain the caller's responsibility.
// No activation on preparation, no retry, no pump and no post-activation key events.
static Class<HanQInputMenuItem> switcher(void) {
    static Class<HanQInputMenuItem> value;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ value=loadSwitcher(); });
    return value;
}

int32_t HanQMenuPrepare(void) {
    if (!NSThread.isMainThread) return 1;
    @try {
        @autoreleasepool {
            if(!switcher()) return 3;
            return fetch(abc) && fetch(kor) ? 0 : 6;
        }
    } @catch (NSException *exception) { return 9; }
}

static BOOL ready(pid_t pid, NSString *from) {
    NSRunningApplication *f=NSWorkspace.sharedWorkspace.frontmostApplication;
    return f && !f.terminated && f.processIdentifier==pid &&
           !IsSecureEventInputEnabled() && [selected() isEqual:from];
}

static BOOL entering;

int32_t HanQMenuActivate(int32_t pid, int32_t toCode, uint64_t *started) {
    if (!NSThread.isMainThread || entering || !started) return 1;
    *started = 0;
    if (pid <= 1 || pid == getpid() || (toCode != 0 && toCode != 1)) return 1;
    int32_t fromCode = 1 - toCode;
    entering=YES;
    @try {
        @autoreleasepool {
            NSString *from=fromCode ? kor : abc, *to=toCode ? kor : abc;
            if(!ready(pid,from)) return 2;
            Class<HanQInputMenuItem> c=switcher();
            if(!c) return 3;
            id<HanQInputOwner> own=[c currentInputSourceOwner];
            if(ownerPID(own)!=pid) return 4;
            id doc=[own targetTSMDocument];
            id<HanQInputMenuItem> item=[c inputSourceWithInputSourceID:to andOwner:own];
            if(!validItem(item,own,to)) return 5;
            if (!fetch(to)) return 6;
            id<HanQInputOwner> cur=[c currentInputSourceOwner];
            if(ownerPID(cur)!=pid) return 7;
            id current=[cur targetTSMDocument];
            // Two unavailable document IDs are not field-level proof.
            if(!(current==doc || [current isEqual:doc]) || !ready(pid,from)) return 8;
            *started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            return [item activateForcibly:nil] ? 0 : 10;
        }
    } @catch (NSException *exception) {
        return *started ? 11 : 9;
    } @finally {
        entering = NO;
    }
}
