import Darwin
import Foundation
import MeshCore

/// Runs macOS's own command-line tools and reads what they print. Nothing here changes a setting.
enum Tool {
    private static let queue = DispatchQueue(label: "mu.digimax.meshwatch.tools", attributes: .concurrent)

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) async -> String {
        await withCheckedContinuation { done in
            queue.async {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch { done.resume(returning: ""); return }
                let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                stop.cancel()
                done.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    static func ping(_ address: String, count: Int, every: Double, within seconds: Int) async -> Reading {
        let text = await run("/sbin/ping", ["-n", "-q", "-c", "\(count)", "-i", "\(every)", "-W", "1000", "-t", "\(seconds)", address],
                             timeout: Double(seconds) + 3)
        return Parse.ping(text, expected: count)
    }

    static func pingAll(_ addresses: [String: String], count: Int, every: Double, within seconds: Int) async -> [String: Reading] {
        await withTaskGroup(of: (String, Reading).self) { group in
            for (key, address) in addresses { group.addTask { (key, await ping(address, count: count, every: every, within: seconds)) } }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    /// The default route; behind a VPN, the one of the interface MeshWatch was set up on.
    static func route(fallback interface: String?) async -> (gateway: String, interface: String)? {
        if let route = Parse.route(await run("/sbin/route", ["-n", "get", "default"], timeout: 5)) { return route }
        guard let interface else { return nil }
        return Parse.route(await run("/sbin/route", ["-n", "get", "-ifscope", interface, "default"], timeout: 5))
    }

    static func arp() async -> [String: String] { Parse.arp(await run("/usr/sbin/arp", ["-an"], timeout: 8)) }

    /// The mesh nodes on this network as unit key → address. With `sweep`, every address is tried first,
    /// because the Mac only knows the hardware addresses of devices it has spoken to.
    static func findNodes(gateway: String, sweep: Bool) async -> [String: String] {
        if sweep {
            _ = await limited(IPv4.neighbours(of: gateway), at: 24) { _ = await run("/sbin/ping", ["-n", "-q", "-c", "1", "-t", "1", $0], timeout: 3); return "" }
        }
        let table = await arp().filter { $0.key != gateway && !$0.value.hasPrefix("ff:") && !$0.value.hasPrefix("01:") }
        let pages = await limited(Array(table.keys), at: 12) {
            await run("/usr/bin/curl", ["-s", "-i", "-m", "4", "--noproxy", "*", "--max-filesize", "65536", "http://\($0)/"], timeout: 6)
        }
        var nodes: [String: String] = [:]
        for (address, page) in pages where Parse.isMeshNode(page) { nodes[MAC.unitKey(table[address]!)] = address }
        return nodes
    }

    private static func limited(_ items: [String], at once: Int, _ work: @escaping @Sendable (String) async -> String) async -> [String: String] {
        await withTaskGroup(of: (String, String).self) { group in
            var waiting = items.makeIterator(), results: [String: String] = [:]
            for _ in 0..<once { if let item = waiting.next() { group.addTask { (item, await work(item)) } } }
            for await (item, result) in group {
                results[item] = result
                if let next = waiting.next() { group.addTask { (next, await work(next)) } }
            }
            return results
        }
    }

    static func apps() async -> [String: Bytes] {
        let table = Parse.nettop(await run("/usr/bin/nettop", ["-P", "-L", "1", "-x", "-t", "external", "-J", "bytes_in,bytes_out"], timeout: 12))
        // nettop cuts names at 15 letters; the program's path gives the whole name.
        return table.reduce(into: [:]) { result, item in
            guard let dot = item.key.lastIndex(of: "."), let pid = pid_t(item.key[item.key.index(after: dot)...]) else { result[item.key] = item.value; return }
            var path = [CChar](repeating: 0, count: 4096)
            let name = proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? AppName.from(path: String(cString: path)) : nil
            result[name.map { "\($0).\(pid)" } ?? item.key] = item.value
        }
    }

    /// The interface's running totals. They roll over at 32 bits for ordinary apps: see `Bytes.sinceRolling`.
    static func counters(of interface: String) -> Bytes? {
        let index = if_nametoindex(interface)
        guard index > 0 else { return nil }
        var request = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var length = 0
        guard sysctl(&request, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&request, 6, &buffer, &length, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                if header.ifm_msglen == 0 { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let data = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self).ifm_data
                    return Bytes(into: Int64(clamping: data.ifi_ibytes), out: Int64(clamping: data.ifi_obytes))
                }
                offset += Int(header.ifm_msglen)
            }
            return nil
        }
    }
}
