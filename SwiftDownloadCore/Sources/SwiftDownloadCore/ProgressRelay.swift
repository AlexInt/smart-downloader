import Foundation

/// 进度只是显示用：同一键只保留最新进度，最多每 200ms 回主线程一次。
/// 排队、解析、保存、成功、失败是状态边界，不被节流吞掉；同键旧进度不能覆盖新状态。
public final class SDProgressRelay<Key: Hashable, Value> {
    private typealias Entry = (value: Value, deliver: (Value) -> Void)
    private let lock = NSLock()
    private let interval: TimeInterval
    private var pending: [Key: Entry] = [:]
    private var scheduled = false

    public init(interval: TimeInterval = 0.2) { self.interval = interval }

    public func submit(_ value: Value, key: Key, progress: Bool, deliver: @escaping (Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if !progress {
            pending.removeValue(forKey: key)
            DispatchQueue.main.async { deliver(value) }
            return
        }
        pending[key] = (value, deliver)
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in self?.flush() }
    }

    private func flush() {
        lock.lock()
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        scheduled = false
        lock.unlock()
        for entry in batch.values { entry.deliver(entry.value) }
    }
}
