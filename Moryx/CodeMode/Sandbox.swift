import Foundation
import JavaScriptCore

// MARK: - Tunables
private nonisolated enum Tunables {
    /// One tool call taking longer than this rejects with "timeout" inside the code.
    static let callTimeout: TimeInterval = 10
    /// A whole run taking longer than this gives {"error":"timeout"}.
    static let runTimeout: TimeInterval = 20
    /// Total time a run's JavaScript may actually execute, so an infinite loop can't keep its thread busy. Waiting on
    /// a tool call doesn't count; real scripts need milliseconds.
    static let executionLimit: TimeInterval = 3
    /// How much the app's memory footprint may grow while JavaScript runs. JSC has no heap limit, and a loop that
    /// allocates reached 5 GB in under a second on the iPhone 18 Pro Max, so this is checked every `watchdogTick`.
    /// It's the whole app's footprint: a model loading at the same time counts too (code mode runs with the 8B
    /// already loaded, so in practice only the JavaScript grows).
    static let memoryCapBytes: UInt64 = 256 << 20
    /// How often the watchdog checks the two limits above while JavaScript is running (not while it's waiting).
    static let watchdogTick: TimeInterval = 0.02
    static let timeoutResult = #"{"error":"timeout"}"#
    static let memoryResult = #"{"error":"memory limit"}"#
}

/// JavaScriptCore's execution time limit. It's exported by the framework but declared only in its private headers.
/// The callback runs on the JavaScript thread when the limit is hit; returning true stops the script.
@_silgen_name("JSContextGroupSetExecutionTimeLimit")
private nonisolated func JSContextGroupSetExecutionTimeLimit(
    _ group: JSContextGroupRef, _ limit: Double,
    _ callback: (@convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool)?,
    _ context: UnsafeMutableRawPointer?)

/// Runs the 8B's JavaScript with only the shortlisted tools in scope. Each run gets a fresh JSVirtualMachine and
/// JSContext, used only on the run's own serial queue (never the main actor).
nonisolated enum Sandbox {
    #if DEBUG
    /// For the self-test only: the latest run's context, held weakly, so a test can check each run frees it.
    static var lastContext: JSContext? { latest.lock.withLock { latest.context } }
    private static let latest = Latest()
    private final class Latest: @unchecked Sendable {
        let lock = NSLock()
        weak var context: JSContext?
    }
    fileprivate static func noteContext(_ c: JSContext) { latest.lock.withLock { latest.context = c } }
    #endif

    /// Runs `code` as the body of an async function and returns its value as JSON (`undefined` becomes `null`),
    /// or {"error":"<name>: <message>"}. Each tool is a global `name(args)` returning a promise of `call`'s parsed
    /// JSON; a result with an "error" key rejects instead. Throws only CancellationError.
    static func run(_ code: String, tools: [Tool],
                    call: @escaping @Sendable (_ tool: String, _ inputJSON: String) async -> String) async throws -> String {
        let run = Run(call: call)
        // The whole-run timeout fires off the JavaScript queue, so it works even if that queue is stuck.
        let timer = Task.detached {
            try await Task.sleep(for: .seconds(Tunables.runTimeout))
            run.finish(.success(Tunables.timeoutResult))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.wait(continuation)
                run.queue.async { run.start(code, toolNames: tools.map(\.name)) }
            }
        } onCancel: {
            run.finish(.failure(CancellationError()))
        }
    }
}

/// One run's state. `outcome` and `continuation` are guarded by `lock`; everything else is touched only on `queue`.
private nonisolated final class Run: @unchecked Sendable {
    // Per-item autorelease pools, so JSValues the API hands back don't outlive the run.
    let queue = DispatchQueue(label: "moryx.codemode.sandbox", autoreleaseFrequency: .workItem)
    private let call: @Sendable (String, String) async -> String
    private let lock = NSLock()
    private var outcome: Result<String, Error>?
    private var continuation: CheckedContinuation<String, Error>?

    private var context: JSContext?
    /// JSON.stringify and JSON.parse, taken before the 8B's code runs so it can't swap them out. Held here, not
    /// captured by the blocks installed in the context: a block holding a JSValue keeps its context alive forever
    /// (context → global → block → JSValue → context), and every run would leak its VM.
    private(set) var stringify: JSValue?
    private(set) var parse: JSValue?
    /// The original Promise.prototype.then as `(promise, onOK, onError)`, so code that replaces `then` can't stop
    /// the run from seeing its result.
    private var attach: JSValue?
    private var calls: [Task<Void, Never>] = []
    /// Set when the watchdog stops the script: the run's result (timeout or memory limit).
    fileprivate var stopped: String?
    private var executed: TimeInterval = 0
    private var baseFootprint: UInt64 = 0

    init(call: @escaping @Sendable (String, String) async -> String) { self.call = call }

    var isFinished: Bool { lock.withLock { outcome != nil } }

    func wait(_ c: CheckedContinuation<String, Error>) {
        let done: Result<String, Error>? = lock.withLock {
            if outcome == nil { continuation = c }
            return outcome
        }
        if let done { c.resume(with: done) }
    }

    /// The first outcome wins; later ones are ignored. Then in-flight calls are cancelled and the context dropped.
    func finish(_ result: Result<String, Error>) {
        let c: CheckedContinuation<String, Error>? = lock.withLock {
            guard outcome == nil else { return nil }
            outcome = result
            defer { continuation = nil }
            return continuation
        }
        c?.resume(with: result)
        // If the queue is stuck in a script the time limit failed to stop, this never runs and the queue is abandoned.
        queue.async { [self] in
            calls.forEach { $0.cancel() }
            calls = []
            // JSContext holds its last exception, a JSValue that holds the context: a cycle that leaks the VM.
            context?.exception = nil
            context = nil
            stringify = nil
            parse = nil
            attach = nil
        }
    }

    // MARK: On `queue`

    func start(_ code: String, toolNames: [String]) {
        guard !isFinished else { return }
        guard let ctx = JSContext(virtualMachine: JSVirtualMachine()) else {
            return finish(.success(Self.error("Error", "no JavaScript context")))
        }
        context = ctx
        #if DEBUG
        Sandbox.noteContext(ctx)
        #endif
        let group = JSContextGetGroup(ctx.jsGlobalContextRef)!
        baseFootprint = Self.footprint()
        Self.armWatchdog(group, self)

        stringify = ctx.objectForKeyedSubscript("JSON").objectForKeyedSubscript("stringify")
        parse = ctx.objectForKeyedSubscript("JSON").objectForKeyedSubscript("parse")
        attach = ctx.evaluateScript("(() => { const then = Promise.prototype.then; return (p, ok, failed) => then.call(p, ok, failed) })()")

        // The blocks below capture only a weak `self`, never a JSValue (see `stringify`).
        for name in toolNames {
            let fn: @convention(block) (JSValue?) -> JSValue? = { [weak self] args in
                guard let self, let ctx = JSContext.current() else { return nil }
                let input = args.flatMap { $0.isUndefined || $0.isNull ? nil : self.stringify?.call(withArguments: [$0])?.toString() }
                return self.callTool(name, input: input ?? "{}", in: ctx)
            }
            ctx.setObject(fn, forKeyedSubscript: name as NSString)
        }

        let promise = ctx.evaluateScript("(async () => {\n\(code)\n})()")
        if let e = ctx.exception {
            return finish(.success(stopped ?? Self.describe(e)))
        }
        let ok: @convention(block) (JSValue?) -> Void = { [weak self] value in
            guard let self, let ctx = JSContext.current() else { return }
            ctx.exception = nil
            let json = value.flatMap { self.stringify?.call(withArguments: [$0]) }
            // JSON.stringify throws on a cycle or a BigInt.
            if let e = ctx.exception { return self.finish(.success(Self.describe(e))) }
            self.finish(.success(json.flatMap { $0.isUndefined ? nil : $0.toString() } ?? "null"))
        }
        let failed: @convention(block) (JSValue?) -> Void = { [weak self] e in
            guard let self else { return }
            self.finish(.success(self.stopped ?? e.map(Self.describe) ?? Self.error("Error", "")))
        }
        if let promise {
            attach?.call(withArguments: [promise, JSValue(object: ok, in: ctx)!, JSValue(object: failed, in: ctx)!])
        }
        // An infinite loop after the first `await` runs while the promise callbacks drain.
        if let stopped { return finish(.success(stopped)) }
        if let e = ctx.exception { finish(.success(Self.describe(e))) }
    }

    /// A promise for one tool call. It settles once: with the parsed result, a rejection for an "error" result,
    /// or "timeout" after `callTimeout`. No call starts once the run has finished (cancelled or timed out).
    private func callTool(_ name: String, input: String, in ctx: JSContext) -> JSValue? {
        JSValue(newPromiseIn: ctx) { [self] resolve, reject in
            guard let resolve, let reject else { return }
            guard !isFinished else {
                reject.call(withArguments: [JSValue(newErrorFromMessage: "cancelled", in: ctx)!])
                return
            }
            let settle = Settle(run: self, resolve: resolve, reject: reject)
            let call = self.call
            let task = Task.detached { [weak self] in
                guard !Task.isCancelled else { return }
                let json = await call(name, input)
                self?.queue.async { settle.result(json) }
            }
            calls.append(task)
            // Weak: the call's Task owns `settle` (and through it the context), so this pending timer doesn't keep
            // the context alive for `callTimeout` after the run ends.
            queue.asyncAfter(deadline: .now() + Tunables.callTimeout) { [weak settle] in
                task.cancel()
                settle?.fail("timeout")
            }
        }
    }

    /// The limit is one tick, and the callback decides whether to stop. Returning false alone doesn't re-arm it on
    /// iOS 27 (the callback ran once and the loop ran on), so the callback sets the limit again before returning.
    private static func armWatchdog(_ group: JSContextGroupRef, _ run: Run) {
        JSContextGroupSetExecutionTimeLimit(group, Tunables.watchdogTick, { ctx, info in
            let run = Unmanaged<Run>.fromOpaque(info!).takeUnretainedValue()
            let stop = run.watchdog()
            if !stop, let ctx, let group = JSContextGetGroup(ctx) { Run.armWatchdog(group, run) }
            return stop
        }, Unmanaged.passUnretained(run).toOpaque())
    }

    /// Called on the JavaScript thread after every `watchdogTick` of continuous execution. True stops the script.
    fileprivate func watchdog() -> Bool {
        executed += Tunables.watchdogTick
        if executed >= Tunables.executionLimit { stopped = Tunables.timeoutResult }
        if Self.footprint() > baseFootprint + Tunables.memoryCapBytes { stopped = Tunables.memoryResult }
        return stopped != nil
    }

    /// The app's physical footprint, as jetsam counts it.
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return ok == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func describe(_ e: JSValue) -> String {
        if e.isObject, let message = e.objectForKeyedSubscript("message"), !message.isUndefined {
            let name = e.objectForKeyedSubscript("name").flatMap { $0.isUndefined ? nil : $0.toString() } ?? "Error"
            return error(name, message.toString())
        }
        return error("Error", e.toString())
    }

    static func error(_ name: String, _ message: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["error": "\(name): \(message)"])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? #"{"error":"Error"}"#
    }
}

/// One call's resolve and reject, used only on the run's queue. The first settle wins, and nothing settles once
/// the run has finished, so no JavaScript runs after that. Holding `run` keeps it alive while JavaScript can run,
/// which the execution-limit callback relies on.
private nonisolated final class Settle: @unchecked Sendable {
    private let run: Run
    private let resolve: JSValue, reject: JSValue
    private var done = false

    init(run: Run, resolve: JSValue, reject: JSValue) { (self.run, self.resolve, self.reject) = (run, resolve, reject) }

    func result(_ json: String) {
        guard !done, !run.isFinished, let parse = run.parse, let ctx = parse.context else { return }
        let value = parse.call(withArguments: [json])
        if let e = ctx.exception {
            ctx.exception = nil
            return fail("bad tool result: \(e)")
        }
        if let value, value.isObject, let error = value.objectForKeyedSubscript("error"), !error.isUndefined {
            return fail(error.toString())
        }
        done = true
        resolve.call(withArguments: [value ?? JSValue(nullIn: ctx)!])
        stopIfTimedOut()
    }

    func fail(_ message: String) {
        guard !done, !run.isFinished, let ctx = reject.context else { return }
        done = true
        reject.call(withArguments: [JSValue(newErrorFromMessage: message, in: ctx)!])
        stopIfTimedOut()
    }

    /// The code resumed by this settle may be stopped by the watchdog. Termination can't be caught, so the run's
    /// promise never settles: end the run now rather than at `runTimeout`.
    private func stopIfTimedOut() {
        if let stopped = run.stopped { run.finish(.success(stopped)) }
    }
}
