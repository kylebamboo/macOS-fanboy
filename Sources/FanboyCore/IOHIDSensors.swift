import Foundation
import CoreFoundation

/// Reads Apple Silicon IOHID temperature sensors (e.g. NAND CH0 temp, PMU dies) via IOKit private symbols.
public final class IOHIDSensorReader: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatValueFn = @convention(c) (CFTypeRef, Int32) -> Double

    private let lock = NSLock()
    private var cachedClient: CFTypeRef?
    private let create: CreateFn?
    private let setMatching: SetMatchingFn?
    private let copyServices: CopyServicesFn?
    private let copyProperty: CopyPropertyFn?
    private let copyEvent: CopyEventFn?
    private let getFloat: GetFloatValueFn?

    public init() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else {
            create = nil; setMatching = nil; copyServices = nil
            copyProperty = nil; copyEvent = nil; getFloat = nil
            return
        }
        func sym<T>(_ name: String, as type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }
        create = sym("IOHIDEventSystemClientCreate", as: CreateFn.self)
        setMatching = sym("IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self)
        copyServices = sym("IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self)
        copyProperty = sym("IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self)
        copyEvent = sym("IOHIDServiceClientCopyEvent", as: CopyEventFn.self)
        getFloat = sym("IOHIDEventGetFloatValue", as: GetFloatValueFn.self)
    }

    public func readTemperatures() -> [(name: String, celsius: Double)] {
        lock.lock()
        defer { lock.unlock() }

        guard let create, let setMatching, let copyServices, let copyProperty, let copyEvent, let getFloat else {
            return []
        }

        func fetchServices() -> [CFTypeRef]? {
            if cachedClient == nil {
                guard let newClient = create(kCFAllocatorDefault)?.takeRetainedValue() else {
                    return nil
                }
                let matching: [String: Any] = [
                    "PrimaryUsagePage": 0xff00,
                    "PrimaryUsage": 5
                ]
                setMatching(newClient, matching as CFDictionary)
                cachedClient = newClient
            }
            guard let client = cachedClient else { return nil }
            return copyServices(client)?.takeRetainedValue() as? [CFTypeRef]
        }

        var services = fetchServices()
        if services == nil || services?.isEmpty == true {
            cachedClient = nil
            services = fetchServices()
        }
        guard let services else {
            return []
        }

        // Deduplicate multiple identical PMU service names by averaging them cleanly.
        var grouped: [String: [Double]] = [:]
        for service in services {
            let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            guard !name.isEmpty else { continue }
            guard let event = copyEvent(service, 15, 0, 0)?.takeRetainedValue() else { continue }
            let temp = getFloat(event, 15 << 16)
            guard temp.isFinite, temp > 10.0, temp < 125.0 else { continue }
            grouped[name, default: []].append(temp)
        }

        return grouped.keys.sorted().compactMap { name in
            guard let vals = grouped[name], !vals.isEmpty else { return nil }
            let avg = vals.reduce(0, +) / Double(vals.count)
            return (name, avg)
        }
    }
}
