//
//  ImageClient.swift
//  EhPanda
//

import Photos
import SwiftUI
import Combine
import Kingfisher
import ComposableArchitecture

struct ImageClient {
    let prefetchImages: ([URL]) async -> Void
    let saveImageToPhotoLibrary: (UIImage) async -> Bool
    let downloadImage: (URL) async -> Result<UIImage, Error>
}

extension ImageClient {
    static let live: Self = .init(
        prefetchImages: { urls in
            var seen = Set<URL>()
            let remote = urls.filter { !$0.isFileURL && seen.insert($0).inserted }
            guard !remote.isEmpty, !Task.isCancelled else { return }
            // An interrupted reader effect must also stop Kingfisher's pending requests.
            let (events, completion) = AsyncStream<Void>.makeStream()
            let worker = ImagePrefetcher(urls: remote, completionHandler: { _, _, _ in
                completion.finish()
            })
            worker.maxConcurrentDownloads = 2
            worker.start()
            defer { worker.stop() }
            for await _ in events {}
        },
        saveImageToPhotoLibrary: { image in
            await withCheckedContinuation { continuation in
                let animatedImage = ReaderAnimatedImageData(image: image)
                let data = animatedImage?.data
                    ?? image.kf.data(format: .unknown)
                if let data {
                    PHPhotoLibrary.shared().performChanges {
                        let request = PHAssetCreationRequest.forAsset()
                        let options = PHAssetResourceCreationOptions()
                        options.uniformTypeIdentifier =
                            animatedImage?.format.typeIdentifier
                        request.addResource(
                            with: .photo,
                            data: data,
                            options: options
                        )
                    } completionHandler: { (isSuccess, _) in
                        continuation.resume(returning: isSuccess)
                    }
                } else {
                    continuation.resume(returning: false)
                }
            }
        },
        downloadImage: { url in
            await withCheckedContinuation { continuation in
                KingfisherManager.shared.retrieveImage(
                    with: url,
                    options: [
                        .processor(
                            ReaderImageProcessor(targetPixelSize: .zero)
                        ),
                        .cacheSerializer(ReaderImageCacheSerializer()),
                        .cacheOriginalImage
                    ]
                ) { result in
                    switch result {
                    case .success(let result):
                        continuation.resume(returning: .success(result.image))
                    case .failure(let error):
                        continuation.resume(returning: .failure(error))
                    }
                }
            }
        }
    )

    func fetchImage(url: URL) async -> Result<UIImage, Error> {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url),
                  let image = ReaderImageProcessor(targetPixelSize: .zero)
                    .process(
                        item: .data(data),
                        options: .init(nil)
                    )
            else { return .failure(AppError.notFound) }
            return .success(image)
        } else {
            return await downloadImage(url)
        }
    }
}

// MARK: API
enum ImageClientKey: DependencyKey {
    static let liveValue = ImageClient.live
    static let previewValue = ImageClient.noop
    static let testValue = ImageClient.unimplemented
}

extension DependencyValues {
    var imageClient: ImageClient {
        get { self[ImageClientKey.self] }
        set { self[ImageClientKey.self] = newValue }
    }
}

// MARK: Test
extension ImageClient {
    static let noop: Self = .init(
        prefetchImages: { _ in },
        saveImageToPhotoLibrary: { _ in false },
        downloadImage: { _ in .success(UIImage()) }
    )

    static func placeholder<Result>() -> Result { fatalError() }

    static let unimplemented: Self = .init(
        prefetchImages: IssueReporting.unimplemented(placeholder: placeholder()),
        saveImageToPhotoLibrary: IssueReporting.unimplemented(placeholder: placeholder()),
        downloadImage: IssueReporting.unimplemented(placeholder: placeholder())
    )
}
