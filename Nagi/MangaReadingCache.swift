import UIKit

@MainActor final class MangaReadingCache {
    static let shared = MangaReadingCache()
    private let images = NSCache<NSString, UIImage>()
    private var ratios: [String: CGFloat] = [:]
    init() { images.totalCostLimit = 64 * 1024 * 1024 }
    func image(key: String) -> UIImage? { images.object(forKey: key as NSString) }
    func ratio(key: String) -> CGFloat? { ratios[key] }
    func insert(_ image: UIImage, key: String) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        ratios[key] = image.size.width / image.size.height
        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        images.setObject(image, forKey: key as NSString, cost: cost)
    }
    func releaseImages() { images.removeAllObjects() }
}
