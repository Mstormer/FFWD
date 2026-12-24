import DiskArbitration
import Foundation
import IOKit
import QuartzCore

/// For the bug report (a user, 2026-12-24: stutter and frozen pictures only off a USB-C drive): where the open file lives and
/// how fast that place hands it over. Numbers and the drive's kind and model; no volume, folder or file names.
enum DriveReport {
    /// Whether the file's disk should be read in one place at a time: it says it spins, or it is an external one that doesn't say
    /// it is solid state (many USB boxes say nothing). FFWD_MKV_SLOW=1 / 0 forces it.
    static func slow(_ url: URL) -> Bool {
        if let f = ProcessInfo.processInfo.environment["FFWD_MKV_SLOW"] { return f == "1" }
        guard let session = DASessionCreate(nil), let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume,
              let disk = DADiskCreateFromVolumePath(nil, session, volume as CFURL) else { return false }
        let internalDisk = (DADiskCopyDescription(disk) as? [String: Any])?[kDADiskDescriptionDeviceInternalKey as String] as? Bool
        var medium: String?
        let media = DADiskCopyIOMedia(disk)
        if media != 0 {
            let found = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault,
                                                        IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
            medium = (found as? [String: Any])?["Medium Type"] as? String
            IOObjectRelease(media)
        }
        return medium == "Rotational" || (medium != "Solid State" && internalDisk != true)
    }

    static func text(_ url: URL, duration: Double, seconds: Double = 6) -> String {
        var out = "  Drive\n"
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else { return out + "    the file can't be reached\n" }
        let type = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let local = fs.f_flags & UInt32(MNT_LOCAL) != 0
        out += "    \(local ? "On a drive of this Mac" : "On a network volume"), \(type)"
        if fs.f_blocks > 0 { out += String(format: ", %.0f%% full", 100 - Double(fs.f_bavail) * 100 / Double(fs.f_blocks)) }
        out += fs.f_flags & UInt32(MNT_RDONLY) != 0 ? ", read only\n" : "\n"
        if local, let session = DASessionCreate(nil), let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume,
           let disk = DADiskCreateFromVolumePath(nil, session, volume as CFURL), let d = DADiskCopyDescription(disk) as? [String: Any] {
            let internalDisk = d[kDADiskDescriptionDeviceInternalKey as String] as? Bool
            let bus = d[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? "unknown"
            let model = (d[kDADiskDescriptionDeviceModelKey as String] as? String ?? "unknown").trimmingCharacters(in: .whitespaces)
            out += "    \(internalDisk == true ? "Internal" : "External"), connected by \(bus), model \(model)\n"
        }
        out += "    Read in one place at a time: \(slow(url) ? "yes" : "no")\n"
        out += "    Read ahead by FFWD: \(local ? "no (left to macOS)" : "yes, for Matroska")\n"
        // a drive that has stopped answering can hold a read for minutes: the report does not wait for it
        final class Box: @unchecked Sendable { let lock = NSLock(); var lines = "" }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            speed(url, duration: duration, deadline: CACurrentMediaTime() + seconds) { line in box.lock.lock(); box.lines += line; box.lock.unlock() }
            done.signal()
        }
        let late = done.wait(timeout: .now() + seconds + 4) == .timedOut
        box.lock.lock(); out += box.lines; box.lock.unlock()
        if late { out += "    The read test did not finish: a read had not come back after \(Int(seconds) + 4) s\n" }
        return out
    }

    /// Jumps first (the drive may still be spinning up: that is part of the answer), then one straight run.
    private static func speed(_ url: URL, duration: Double, deadline: Double, say: (String) -> Void) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { say("    Read test: the file can't be opened\n"); return }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)                    // from the drive, not from memory (what is already cached may still be)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return }
        let size = Int(st.st_size), piece = 1 << 20
        var buffer = [UInt8](repeating: 0, count: piece), times: [Double] = []
        if duration > 0 { say(String(format: "    The video needs about %.1f MB/s\n", Double(size) / duration / 1e6)) }
        for k in [7, 2, 9, 4, 1, 8, 3, 6] where size > piece && CACurrentMediaTime() < deadline {
            let t = CACurrentMediaTime()
            guard pread(fd, &buffer, piece, off_t((size - piece) / 10 * k)) > 0 else { say("    A read failed, error \(errno)\n"); return }
            times.append((CACurrentMediaTime() - t) * 1000)
        }
        if let first = times.first {
            let sorted = times.sorted()
            say(String(format: "    %d jumps of 1 MB: first %.0f ms, median %.0f ms, slowest %.0f ms\n", times.count, first, sorted[sorted.count / 2], sorted.last!))
        }
        var at = size / 2, read = 0
        let began = CACurrentMediaTime()
        while read < 64 << 20, at < size, CACurrentMediaTime() < deadline {
            let n = pread(fd, &buffer, piece, off_t(at))
            guard n > 0 else { break }
            read += n; at += n
        }
        let took = CACurrentMediaTime() - began
        if read > 0, took > 0 { say(String(format: "    Straight reading: %.0f MB/s over %.0f MB\n", Double(read) / took / 1e6, Double(read) / 1e6)) }
    }
}
