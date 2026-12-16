import AppKit

/// A click of the trackpad under the fingers during a two-finger swipe. AppKit's haptics
/// (`NSHapticFeedbackManager`) send every trackpad the same waveform, whatever the pattern, and each
/// plays it if fingers are on it. The built-in trackpad's is felt; a Magic Trackpad's is about half
/// as strong and only felt while pressing down, as in a drag, so during a swipe it's lost (Austin;
/// AltTab has the same, lwouis/alt-tab-macos#5110). Repeating it only gives faint, plasticky taps.
/// So a Magic Trackpad is clicked directly, through MultitouchSupport: a private framework, loaded
/// at run time so nothing links against it, whose actuator the sandbox opens only with the
/// `AppleActuatorDeviceUserClient` exception in the entitlements. Without either, only AppKit's
/// click is left.
enum TrackpadClick {
    /// A click on a trackpad other than the built-in one: one of MultitouchSupport's actuations
    /// (3 is a Magic Trackpad's lightest real click, 4 a normal one, 6 a force click; 15 is AppKit's
    /// faint one, a low hum when scaled up) at a share of its strength. AppKit's click has one strength.
    nonisolated struct Click: Sendable {
        let actuationID: Int32
        let strength: Float

        /// Letting go would now close the tab. Austin: at full strength "way too strong", at 0.5 a
        /// good click but still a little heavy.
        static let armed = Click(actuationID: 3, strength: 0.3)
    }

    static func play(_ click: Click) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        MultitouchSupport.shared?.clickExternal(click)
    }
}

/// The few MultitouchSupport functions the click needs, and an open actuator per trackpad other
/// than the built-in one. Off the main thread: opening an actuator waits up to 5 seconds for a
/// trackpad still being set up (one just reconnected), which would stall the swipe.
private nonisolated final class MultitouchSupport: @unchecked Sendable {
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias GetDeviceID = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
    private typealias IsBuiltIn = @convention(c) (UnsafeRawPointer) -> Bool
    private typealias CreateActuator = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef, UInt32) -> Int32
    private typealias Close = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float32, Float32) -> Int32

    /// Nil if the framework or any of its functions is missing.
    static let shared = MultitouchSupport()

    private let createList: CreateList
    private let getDeviceID: GetDeviceID
    private let isBuiltIn: IsBuiltIn
    private let createActuator: CreateActuator
    private let open: Open
    private let close: Close
    private let actuate: Actuate
    /// Everything below is only touched on this queue.
    private let queue = DispatchQueue(label: "dev.baldyeagle.cormorant.trackpad-click", qos: .userInteractive)
    /// By device ID, so a trackpad connected later gets one and one disconnected loses its own.
    private var actuators: [UInt64: CFTypeRef] = [:]

    private init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY),
              let createList = dlsym(handle, "MTDeviceCreateList"),
              let getDeviceID = dlsym(handle, "MTDeviceGetDeviceID"),
              let isBuiltIn = dlsym(handle, "MTDeviceIsBuiltIn"),
              let createActuator = dlsym(handle, "MTActuatorCreateFromDeviceID"),
              let open = dlsym(handle, "MTActuatorOpen"),
              let close = dlsym(handle, "MTActuatorClose"),
              let actuate = dlsym(handle, "MTActuatorActuate") else { return nil }
        self.createList = unsafeBitCast(createList, to: CreateList.self)
        self.getDeviceID = unsafeBitCast(getDeviceID, to: GetDeviceID.self)
        self.isBuiltIn = unsafeBitCast(isBuiltIn, to: IsBuiltIn.self)
        self.createActuator = unsafeBitCast(createActuator, to: CreateActuator.self)
        self.open = unsafeBitCast(open, to: Open.self)
        self.close = unsafeBitCast(close, to: Close.self)
        self.actuate = unsafeBitCast(actuate, to: Actuate.self)
    }

    /// Clicks every trackpad but the built-in one. Unlike AppKit's, this click plays whether or not
    /// fingers are on the trackpad, so the built-in one is left to AppKit: it would click with no one
    /// touching it while the fingers are on a Magic Trackpad.
    func clickExternal(_ click: TrackpadClick.Click) {
        queue.async { [self] in
            refresh()
            for (id, actuator) in actuators where !play(click, on: actuator) {
                // A trackpad that slept or reconnected keeps its ID but not its connection: open it
                // again and retry once, so the first swipe after a wake still clicks.
                _ = close(actuator)
                actuators[id] = nil
                if let reopened = openActuator(id), play(click, on: reopened) { actuators[id] = reopened }
            }
        }
    }

    private func play(_ click: TrackpadClick.Click, on actuator: CFTypeRef) -> Bool {
        // The last argument is the time scale, 1 as the window server passes it for its own clicks.
        actuate(actuator, click.actuationID, 0, click.strength, 1) == 0
    }

    private func openActuator(_ id: UInt64) -> CFTypeRef? {
        guard let actuator = createActuator(id)?.takeRetainedValue(), open(actuator, 0) == 0 else { return nil }
        return actuator
    }

    /// Opens an actuator for each trackpad other than the built-in one not yet open, and closes those
    /// no longer connected.
    private func refresh() {
        guard let list = createList()?.takeRetainedValue() else { return }
        var connected: Set<UInt64> = []
        // The list is the devices' only owner.
        withExtendedLifetime(list) {
            for index in 0..<CFArrayGetCount(list) {
                guard let device = CFArrayGetValueAtIndex(list, index), !isBuiltIn(device) else { continue }
                var id: UInt64 = 0
                guard getDeviceID(device, &id) == 0 else { continue }
                connected.insert(id)
                if actuators[id] == nil { actuators[id] = openActuator(id) }
            }
        }
        for (id, actuator) in actuators where !connected.contains(id) {
            _ = close(actuator)
            actuators[id] = nil
        }
    }
}
