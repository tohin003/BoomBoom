import Foundation
import Testing

/// Settings that live only as long as the test. A `UserDefaults(suiteName:)` of its own would leave a file in the
/// `Library/Preferences` of whoever runs the tests, one for each test and run. The typed getters (`string(forKey:)`,
/// `integer(forKey:)` …) all read through `object(forKey:)`; the typed setters each need their own line.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init() {
        // No suite: the object never has a domain of its own to write to.
        super.init(suiteName: nil)!
    }

    var keys: [String] { lock.withLock { Array(values.keys) } }

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func set(_ value: Int, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Float, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: URL?, forKey key: String) { set(value as Any?, forKey: key) }
}

@Suite struct MemoryDefaultsTests {
    @Test func everyKindOfValueComesBackAndNothingReachesTheRealSettings() {
        let defaults = MemoryDefaults()
        let key = "boom.memory.test"
        defaults.set("text", forKey: key)
        #expect(defaults.string(forKey: key) == "text")
        defaults.set(7, forKey: key)
        #expect(defaults.integer(forKey: key) == 7)
        defaults.set(Float(0.5), forKey: key)
        #expect(defaults.float(forKey: key) == 0.5)
        defaults.set(0.25, forKey: key)
        #expect(defaults.double(forKey: key) == 0.25)
        defaults.set(true, forKey: key)
        #expect(defaults.bool(forKey: key))
        defaults.set(Data([1, 2]), forKey: key)
        #expect(defaults.data(forKey: key) == Data([1, 2]))
        defaults.set(["a", "b"], forKey: key)
        #expect(defaults.stringArray(forKey: key) == ["a", "b"] && defaults.array(forKey: key)?.count == 2)
        #expect(UserDefaults.standard.object(forKey: key) == nil && MemoryDefaults().object(forKey: key) == nil)
        defaults.removeObject(forKey: key)
        #expect(defaults.object(forKey: key) == nil && defaults.string(forKey: key) == nil)
    }
}
