import Foundation
import IOKit
import MK3Kit

/// USB presence is independent of Input Monitoring and of who owns the displays.
final class HardwarePresence {
    private var port: IONotificationPortRef?
    private var iterators = [io_iterator_t]()
    private var present: Bool?
    private var onChange: ((Bool) -> Void)?

    private static func matching() -> CFMutableDictionary {
        let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        match["idVendor"] = MK3.vendorID
        match["idProduct"] = MK3.productID
        return match as CFMutableDictionary
    }

    private static func drain(_ iterator: io_iterator_t) {
        var service = IOIteratorNext(iterator)
        while service != 0 {
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
    }

    private func update() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, Self.matching())
        let connected = service != 0
        if connected { IOObjectRelease(service) }
        guard present != connected else { return }
        present = connected
        onChange?(connected)
    }

    func start(_ onChange: @escaping (Bool) -> Void) {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        self.onChange = onChange
        IONotificationPortSetDispatchQueue(port, .main)
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(port, event, Self.matching(), { context, iterator in
                HardwarePresence.drain(iterator)
                if let context { Unmanaged<HardwarePresence>.fromOpaque(context).takeUnretainedValue().update() }
            }, Unmanaged.passUnretained(self).toOpaque(), &iterator)
            if status == KERN_SUCCESS {
                iterators.append(iterator)
                Self.drain(iterator)
            }
        }
        update()
    }

    func stop() {
        onChange = nil
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators.removeAll()
        if let port { IONotificationPortDestroy(port) }
        port = nil
        present = nil
    }

    deinit { stop() }
}
