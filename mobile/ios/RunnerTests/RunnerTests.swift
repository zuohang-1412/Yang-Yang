import Foundation
import Testing

struct RunnerTests {
  @Test func startupBundle() {
    let app = Bundle.main
    #expect(app.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "秧秧")
    #expect(app.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") == nil)
    #expect(app.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") == nil)
  }
}
