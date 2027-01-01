import CoreImage
import Foundation
import LiltCore
import Vision

/// Takes what stands out in a picture off its background, on this Mac and with nothing left running afterwards.
enum PictureCutout {
    /// `picture` with everything but its people, animals and things made transparent, as large as it was.
    static func cut(_ picture: CGImage, control: FileWorkControl) -> Result<CGImage, FileTransformRefusal> {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: picture)
        do {
            let looked = control.step(cancel: { request.cancel() }) { Result { try handler.perform([request]) } }
            guard !control.isStopped else { return .failure(.failed) }
            try looked.get()
            guard let found = request.results?.first, !found.allInstances.isEmpty else { return .failure(.noSubject) }
            let mask = try found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler)
            guard !control.isStopped, let cutout = compose(picture, mask: mask) else { return .failure(.failed) }
            return .success(cutout)
        } catch {
            return .failure(.failed)
        }
    }

    private static func compose(_ picture: CGImage, mask: CVPixelBuffer) -> CGImage? {
        let original = CIImage(cgImage: picture)
        // The mask is a share for each pixel and not a colour, so no colour space may bend it.
        let share = CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()])
        let subject = picture.hasTransparency ? original : withoutBackgroundLight(original, share: share)
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        let space = picture.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        return context.createCGImage(subject.masked(by: share), from: original.extent, format: picture.bitsPerComponent > 8 ? .RGBA16 : .RGBA8,
                                     colorSpace: space)
    }

    /// Hair and soft edges let the background through, and on another one they would keep a rim of the old. So where
    /// the subject is not solid, it takes the colours of its solid part nearby.
    private static func withoutBackgroundLight(_ original: CIImage, share: CIImage) -> CIImage {
        let extent = original.extent, side = Double(max(extent.width, extent.height))
        // The outermost pixels hold some of the background even where the mask is sure of them.
        let inner = share.clampedToExtent().applyingGaussianBlur(sigma: max(0.7, side * 0.0015))
            .applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: share]).cropped(to: extent)
        let solid = original.masked(by: inner.ramp(25, from: -23.5))
        // Near the solid part the colour right beside it counts. Further out, along a strand of hair, that of the whole head does.
        let far = solid.applyingGaussianBlur(sigma: side * 0.012).applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.02)])
        let spread = solid.applyingGaussianBlur(sigma: side * 0.003)
            .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: far]).cropped(to: extent)
        // Not at all where it is solid, and more the less of it there is, as far as the colour reaches.
        let amount = inner.ramp(-1 / 0.6, from: 0.98 / 0.6).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.7])
            .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: spread.ramp(200, of: 3, from: 0)])
        return spread.unpremultiplyingAlpha().settingAlphaOne(in: extent).masked(by: amount.cropped(to: extent), over: original)
    }
}

private extension CIImage {
    func masked(by share: CIImage, over background: CIImage? = nil) -> CIImage {
        applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: background ?? CIImage.clear.cropped(to: extent), kCIInputMaskImageKey: share])
    }

    /// In grey, one channel (3 is alpha) times `scale` plus `start`, between 0 and 1.
    func ramp(_ scale: CGFloat, of channel: Int = 0, from start: CGFloat) -> CIImage {
        let row = CIVector(values: (0..<4).map { $0 == channel ? scale : 0 }, count: 4)
        return applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row, "inputGVector": row, "inputBVector": row, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: start, y: start, z: start, w: 1),
        ]).applyingFilter("CIColorClamp")
    }
}
