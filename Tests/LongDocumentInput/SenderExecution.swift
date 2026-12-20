import AppKit

// Experimental transport mode. Keep AppKit's main loop running while the
// complete guard -> prepare -> post sequence stays on one input thread.
// NSRunningApplication's changing properties refresh with the main run loop;
// this changes servicing, never the per-edge validation or its result lifetime.
enum LongSenderExecution {
    static var enabled:Bool { ProcessInfo.processInfo.environment["HANQ_LONG_MAIN_LOOP"] == "1" }
    static var evidence:[String:Any] {
        ["mainLoopRequested":enabled,"senderOnMainThread":Thread.isMainThread]
    }
    static func run(enabled:Bool,prepare:@escaping ()->Void,work:@escaping ()->Void) {
        guard enabled else { work();return }
        precondition(Thread.isMainThread)
        NSApplication.shared.setActivationPolicy(.prohibited)
        prepare()
        let worker=Thread {
            work()
            // The worker has completed held-key cleanup and stopped its tap.
            DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
        }
        worker.name="HanQ owned test input"
        worker.qualityOfService = .default
        worker.start()
        NSApplication.shared.run()
    }
}
