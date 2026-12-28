import SwiftUI
import UIKit

/// UIKit owns pinch, pan and zoom limits. A/B uses the same scroll view and normalized center.
struct ImageZoomView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> ImageZoomScrollView { ImageZoomScrollView(frame: .zero) }
    func updateUIView(_ view: ImageZoomScrollView, context: Context) { view.setImage(url) }
}
final class ImageZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var url: URL?
    private var lastSize = CGSize.zero
    private var fitting = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self; minimumZoomScale = 1; maximumZoomScale = 8
        showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never; backgroundColor = .black
        imageView.contentMode = .scaleAspectFit; addSubview(imageView)
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        tap.numberOfTapsRequired = 2; addGestureRecognizer(tap)
        accessibilityLabel = "Ảnh so sánh. Chụm để thu phóng; chạm hai lần để phóng to hoặc vừa màn hình."
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }
    func setImage(_ newURL: URL) {
        guard newURL != url else { return }
        let zoom = zoomScale, center = normalizedCenter()
        url = newURL; imageView.image = UIImage(contentsOfFile: newURL.path)
        fit(zoom: zoom, center: center)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize && bounds.width > 0 && bounds.height > 0 {
            let center = normalizedCenter(viewport: lastSize == .zero ? bounds.size : lastSize)
            fit(zoom: zoomScale, center: center)
        }
    }
    func normalizedCenter(viewport: CGSize? = nil) -> CGPoint {
        let size = viewport ?? bounds.size
        guard contentSize.width > 0, contentSize.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(1, max(0, (contentOffset.x + size.width / 2) / contentSize.width)),
                       y: min(1, max(0, (contentOffset.y + size.height / 2) / contentSize.height)))
    }
    private func fit(zoom: CGFloat, center: CGPoint) {
        guard !fitting, bounds.width > 0, bounds.height > 0, let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
        fitting = true; defer { fitting = false }
        lastSize = bounds.size
        setZoomScale(1, animated: false)
        let ratio = min(bounds.width / image.size.width, bounds.height / image.size.height)
        imageView.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * ratio, height: image.size.height * ratio))
        contentSize = imageView.bounds.size
        setZoomScale(min(maximumZoomScale, max(1, zoom)), animated: false)
        centerImage()
        let x = center.x * contentSize.width - bounds.width / 2
        let y = center.y * contentSize.height - bounds.height / 2
        contentOffset = CGPoint(x: min(max(-contentInset.left, x), max(-contentInset.left, contentSize.width - bounds.width + contentInset.right)),
                                y: min(max(-contentInset.top, y), max(-contentInset.top, contentSize.height - bounds.height + contentInset.bottom)))
    }
    private func centerImage() {
        contentInset = UIEdgeInsets(top: max(0, (bounds.height - contentSize.height) / 2), left: max(0, (bounds.width - contentSize.width) / 2),
                                   bottom: max(0, (bounds.height - contentSize.height) / 2), right: max(0, (bounds.width - contentSize.width) / 2))
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { if !fitting { centerImage() } }
    @objc private func doubleTap(_ recognizer: UITapGestureRecognizer) { toggleZoom(at: recognizer.location(in: imageView)) }
    func toggleZoom(at point: CGPoint, animated: Bool = true) {
        if zoomScale > 1.01 { setZoomScale(1, animated: animated) }
        else {
            let scale: CGFloat = 3
            zoom(to: CGRect(x: point.x - bounds.width / scale / 2, y: point.y - bounds.height / scale / 2, width: bounds.width / scale, height: bounds.height / scale), animated: animated)
        }
    }
}
