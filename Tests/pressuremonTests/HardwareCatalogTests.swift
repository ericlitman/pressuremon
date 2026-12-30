import Foundation
import ImageIO
@testable import PressuremonKit
import Testing

struct HardwareCatalogTests {
    private static let ser10 = HardwareInfo(
        chip: "AMD Ryzen AI 9 HX 470 w/ Radeon 890M", sysVendor: "AZW", productName: "SER"
    )
    private static let minisforum = HardwareInfo(
        chip: "AMD Ryzen AI 9 HX 370 w/ Radeon 890M",
        sysVendor: "Micro Computer", productName: "AI Series / F8BAC"
    )

    @Test(arguments: [
        (ser10, "beelink-ser10"),
        (minisforum, "minisforum-ai-x1"),
        (HardwareInfo(chip: "amd ryzen ai 9 hx 470", sysVendor: " azw ", productName: "ser\n"),
         "beelink-ser10"),
        (HardwareInfo(chip: "AMD Ryzen AI 9 HX 370", sysVendor: "AZW", productName: "SER"), nil),
        (HardwareInfo(chip: "AMD Ryzen AI 9 HX 470", sysVendor: "AZW", productName: "SER9"), nil),
        (HardwareInfo(chip: "Intel Xeon", sysVendor: "Dell Inc.", productName: "R740"), nil),
        (HardwareInfo(), nil),
    ] as [(HardwareInfo, String?)])
    func bundledCatalogMatches(hardware: HardwareInfo, expected: String?) {
        #expect(HardwareCatalog.shared.match(hardware)?.id == expected)
    }

    @Test(arguments: [ser10, minisforum])
    func bundledImagesAreNormalized(hardware: HardwareInfo) throws {
        let catalog = HardwareCatalog.shared
        let entry = try #require(catalog.match(hardware))
        let url = try #require(catalog.imageURL(for: entry))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 256)
        #expect(image.height == 256)
        #expect(image.bitsPerPixel == 32)
        #expect(![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo))
    }

    @Test(arguments: [
        (["vendor", "vendor+product", "all"], "all"),
        (["all", "vendor+product", "vendor"], "all"),
        (["vendor", "vendor+product"], "vendor+product"),
        (["vendor", "cpu"], "vendor"),
        (["cpu", "vendor"], "cpu"),
        (["empty"], nil),
    ] as [([String], String?)])
    func mostSpecificRuleWins(order: [String], expected: String?) {
        let rules = [
            "vendor": HardwareMatchRule(sysVendor: "AZW"),
            "cpu": HardwareMatchRule(cpuContains: "HX 470"),
            "vendor+product": HardwareMatchRule(sysVendor: "AZW", productName: "SER"),
            "all": HardwareMatchRule(sysVendor: "AZW", productName: "SER", cpuContains: "HX 470"),
            "empty": HardwareMatchRule(sysVendor: " ", productName: ""),
        ]
        let entries = order.map {
            HardwareCatalogEntry(id: $0, displayName: $0, image: "none.png", match: rules[$0]!)
        }
        let catalog = HardwareCatalog(entries: entries, baseURL: URL(fileURLWithPath: "/"))
        #expect(catalog.match(Self.ser10)?.id == expected)
        #expect(entries.allSatisfy { catalog.imageURL(for: $0) == nil })
    }

    @Test(arguments: [
        ("Mac mini (Mac17.16)", "Mac17,16"),
        ("Mac14.14 / Apple M2 Max", "Mac14,14"),
        ("Mac14,14", "Mac14,14"),
    ])
    func appleProductCode(raw: String, expected: String) {
        #expect(HardwareInfo.appleProductCode(from: raw) == expected)
    }

    @Test(arguments: [
        ("pro14", "http://pro14:19999"),
        ("  pro14\n", "http://pro14:19999"),
        ("myhost.tail.ts.net", "http://myhost.tail.ts.net:19999"),
        ("100.64.0.1", "http://100.64.0.1:19999"),
        ("[fd7a::1]", "http://[fd7a::1]:19999"),
        ("pro14:19999", "http://pro14:19999"),
        ("myhost:19998", "https://myhost:19998"),
        ("localhost:19998", "http://localhost:19998"),
        ("[::1]:19998", "http://[::1]:19998"),
        ("https://pro14:19999", "https://pro14:19999"),
        ("https://netdata.example.com", "https://netdata.example.com"),
        ("http://pro14", "http://pro14"),
    ])
    func acceptedAddresses(input: String, expected: String) throws {
        #expect(try NetdataURLParser.parse(input).get().absoluteString == expected)
    }

    @Test(arguments: [
        ("", .empty), (" \n", .empty),
        ("ftp://pro14", .unsupportedScheme),
        ("http://", .invalidAddress), (":19999", .invalidAddress),
        ("my host", .invalidAddress), ("pro14:port", .invalidAddress),
        ("user:secret@pro14", .credentials), ("https://user@pro14", .credentials),
        ("pro14?token=1", .queryOrFragment), ("http://pro14#host", .queryOrFragment),
    ] as [(String, ManualURLError)])
    func rejectedAddresses(input: String, expected: ManualURLError) {
        #expect(NetdataURLParser.parse(input) == .failure(expected))
    }
}
