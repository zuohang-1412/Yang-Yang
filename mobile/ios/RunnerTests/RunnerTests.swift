import Foundation
import Testing

struct RunnerTests {
  @Test func startupBundle() {
    let app = Bundle.main
    #expect(app.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "秧秧")
    #expect(app.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") == nil)
    let prompt = app.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String
    #expect(prompt?.contains("存到相册") == true)
  }
}
