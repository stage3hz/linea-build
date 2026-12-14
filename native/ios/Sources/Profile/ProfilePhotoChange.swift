import AVFoundation
import ImageIO
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Changing the profile's photo and banner (the reference's ProfileScreen.tsx `pickMedia`, `applyAvatar`,
/// `removeMedia` and PlatinaStudio.tsx `upload`): a tap on the avatar or the banner asks «Фото или GIF», «Видео до 10
/// секунд» (Platina), «Убрать». A still photo of the avatar goes through the round cropper; a GIF stays animated; a
/// video (and any banner) is a Platina decoration. A banner photo is shown on the profile first and uploaded after
/// «Установить баннер». Photos are decoded and written anew (no metadata); videos are encoded anew without metadata
/// (Video/VideoPrepare.swift). The pickers need no permission: they show only what the person picks.
final class ProfilePhotoChange: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let messenger: Messenger
    private weak var host: UIViewController?
    private var kind = "avatar"
    private(set) var busy = false
    /// Busy started or ended (a spinner, «Загружаем…»).
    var onBusy: ((Bool) -> Void)?
    /// Words for the person: (words, isError).
    var onNotice: ((String, Bool) -> Void)?

    private static let avatarEdge = 1024
    private static let profileLimit = 4 * 1024 * 1024
    /// A GIF for the avatar: up to 20 MB (the owner's rule; the server's MAX_AVATAR_GIF_BYTES).
    private static let gifLimit = 20 * 1024 * 1024
    private static let videoLimit = 8 * 1024 * 1024

    init(messenger: Messenger, host: UIViewController) {
        self.messenger = messenger
        self.host = host
        super.init()
    }

    private var platina: Bool { return PlatinaState.shared.active }

    private func say(_ words: String, error: Bool) {
        if let onNotice { return onNotice(words, error) }
        guard let host, !words.isEmpty else { return }
        let alert = UIAlertController(title: nil, message: words, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Понятно", style: .default, handler: nil))
        host.present(alert, animated: true, completion: nil)
    }

    private func setBusy(_ value: Bool) {
        busy = value
        onBusy?(value)
    }

    /// The sheet of a tap on the avatar ("avatar") or the banner ("banner").
    func ask(kind: String) {
        guard let host, !busy else { return }
        self.kind = kind
        let own = PersonLook(messenger.ownProfile)
        let hasAvatar = !((messenger.ownProfile["avatarId"] as? String) ?? "").isEmpty || !own.avatarVideoId.isEmpty
        let has = kind == "avatar" ? hasAvatar : (!own.bannerId.isEmpty || !own.bannerPreset.isEmpty)
        let note = platina ? nil : (kind == "banner" ? "Баннер и видео доступны с Platina." : "Видео-аватар доступен с Platina.")
        // The reference's Sheet «Баннер профиля» / «Фото профиля» (ProfileScreen.tsx): Buttons 10 apart — the main «(Выбрать)
        // фото или GIF» (image-outline), the quiet «Видео до 10 секунд» (videocam-outline), «Убрать» (trash-outline, danger)
        // when there is one, and without Platina the words (12, line 18, `muted`).
        let photo = SettingsButton(label: kind == "banner" ? "Фото или GIF" : "Выбрать фото или GIF", kind: .primary, icon: "image-outline")
        photo.isEnabled = kind == "avatar" || platina
        let video = SettingsButton(label: "Видео до 10 секунд", kind: .secondary, icon: "videocam-outline")
        video.isEnabled = platina
        var parts: [UIView] = [photo, video]
        var removeButton: SettingsButton?
        if has {
            let made = SettingsButton(label: "Убрать", kind: .danger, icon: "trash-outline")
            parts.append(made)
            removeButton = made
        }
        if let note { parts.append(SettingsLook.para(note, size: 12, color: Theme.muted, line: 18)) }
        let sheet = ChoiceSheet(heading: kind == "banner" ? "Баннер профиля" : "Фото профиля", parts: parts, gap: 10)
        photo.onPress = { [weak self, weak sheet] in sheet?.dismiss(animated: true) { self?.pickPhoto() } }
        video.onPress = { [weak self, weak sheet] in sheet?.dismiss(animated: true) { self?.pickVideo() } }
        removeButton?.onPress = { [weak self, weak sheet] in sheet?.dismiss(animated: true) { self?.remove() } }
        host.present(sheet, animated: true, completion: nil)
    }

    func pickVideoAvatar() {
        kind = "avatar"
        pickVideo()
    }

    // MARK: Photos and GIFs

    private func pickPhoto() {
        guard let host else { return }
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        host.present(picker, animated: true, completion: nil)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true, completion: nil)
        guard let provider = results.first?.itemProvider else { return }
        if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.gif.identifier) { [weak self] (data: Data?, _: Error?) -> Void in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let data else { return self.say("Не удалось выбрать файл.", error: true) }
                    self.takeGif(data)
                }
            }
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] (url: URL?, _: Error?) -> Void in
            // The file is only there during this call: it is decoded here, off the main queue.
            let picture = url.flatMap { ProfilePhotoChange.decode($0) }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let picture else { return self.say("Не удалось выбрать фото.", error: true) }
                self.takePhoto(picture)
            }
        }
    }

    /// The picture upright, at most 4096 px across (HEIC included), as a fresh bitmap.
    static func decode(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private func takePhoto(_ picture: UIImage) {
        guard let host else { return }
        if kind == "banner" {
            let preview = BannerPreviewViewController(messenger: messenger, picture: picture)
            preview.onSet = { [weak self] in self?.uploadBanner(picture) }
            preview.onAgain = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.pickPhoto() }
            }
            host.present(preview, animated: true, completion: nil)
            return
        }
        let cropper = AvatarCropperViewController(picture: picture)
        cropper.onDone = { [weak self] (crop: CGRect) -> Void in self?.applyAvatar(picture, crop: crop) }
        host.present(cropper, animated: true, completion: nil)
    }

    /// Crop to the circle's square, then an avatar-sized JPEG, as the reference (1024 px, quality 0.86).
    private func applyAvatar(_ picture: UIImage, crop: CGRect) {
        guard !busy else { return }
        guard let source = picture.cgImage, crop.width.isFinite, crop.width >= 1, crop.width <= CGFloat(Int.max / 2) else { return say("Не удалось сохранить фото.", error: true) }
        let edge = CGFloat(min(ProfilePhotoChange.avatarEdge, Int(crop.width)))
        setBusy(true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let jpeg: Data? = autoreleasepool {
                guard let square = source.cropping(to: crop) else { return nil }
                return ProfilePhotoChange.renderJPEG(UIImage(cgImage: square), size: CGSize(width: edge, height: edge), quality: 0.86)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let jpeg else { return self.fail("Не удалось сохранить фото.") }
                self.uploadAvatar(jpeg)
            }
        }
    }

    private static func renderJPEG(_ picture: UIImage, size: CGSize, quality: CGFloat) -> Data? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { (_: UIGraphicsImageRendererContext) -> Void in
            picture.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: quality)
    }

    private func uploadAvatar(_ jpeg: Data) {
        upload(jpeg, name: "avatar.jpg", mimeType: "image/jpeg", failure: "Не удалось сохранить фото.") { [weak self] (attachment: [String: Any]) -> Void in
            guard let self else { return }
            let type = attachment["mimeType"] as? String ?? "image/jpeg"
            let size = (attachment["size"] as? NSNumber)?.intValue ?? 0
            if !type.hasPrefix("image/") { return self.fail("Для профиля нужна фотография.") }
            if size > ProfilePhotoChange.profileLimit { return self.fail("После обработки фото больше 4 МБ. Выбери изображение меньшего размера.") }
            // The new photo is applied at once (the name / bio draft stays a draft).
            self.patch(["avatarId": attachment["id"] as? String ?? ""], done: "Фото профиля обновлено.", failure: "Не удалось сохранить фото.")
        }
    }

    private func takeGif(_ data: Data) {
        if kind == "banner" {
            upload(data, name: "banner.gif", mimeType: "image/gif", failure: "Не удалось загрузить файл.") { [weak self] (attachment: [String: Any]) -> Void in
                self?.patch(["bannerId": attachment["id"] as? String ?? ""], done: "Баннер обновлён.", failure: "Не удалось загрузить файл.")
            }
            return
        }
        if data.count > ProfilePhotoChange.gifLimit { return say("GIF больше 20 МБ. Выбери покороче.", error: true) }
        upload(data, name: "avatar.gif", mimeType: "image/gif", failure: "Не удалось сохранить GIF.") { [weak self] (attachment: [String: Any]) -> Void in
            guard let self else { return }
            if ((attachment["size"] as? NSNumber)?.intValue ?? 0) > ProfilePhotoChange.gifLimit { return self.fail("GIF больше 20 МБ. Выбери покороче.") }
            self.patch(["avatarId": attachment["id"] as? String ?? ""], done: "Фото профиля обновлено.", failure: "Не удалось сохранить GIF.")
        }
    }

    /// A banner needs no more than ~1500 px across; this also keeps it under the profile limit.
    private func uploadBanner(_ picture: UIImage) {
        guard !busy else { return }
        let width = min(1500, picture.size.width * picture.scale)
        let height = (picture.size.height / max(1, picture.size.width) * width).rounded()
        setBusy(true)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let jpeg: Data? = autoreleasepool {
                ProfilePhotoChange.renderJPEG(picture, size: CGSize(width: width, height: height), quality: 0.85)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let jpeg else { return self.fail("Не удалось загрузить файл.") }
                self.upload(jpeg, name: "banner.jpg", mimeType: "image/jpeg", failure: "Не удалось загрузить файл.") { [weak self] (attachment: [String: Any]) -> Void in
                    self?.patch(["bannerId": attachment["id"] as? String ?? ""], done: "Баннер обновлён.", failure: "Не удалось загрузить файл.")
                }
            }
        }
    }

    // MARK: Videos

    private func pickVideo() {
        guard let host, platina else { return }
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.mediaTypes = [UTType.movie.identifier]
        // The system's trimmer: up to 10 seconds, encoded at 960×540 as the reference asks.
        picker.allowsEditing = true
        picker.videoMaximumDuration = 10
        picker.videoExportPreset = AVAssetExportPreset960x540
        picker.delegate = self
        host.present(picker, animated: true, completion: nil)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true, completion: nil)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true, completion: nil)
        guard let url = info[.mediaURL] as? URL else { return say("Не удалось выбрать файл.", error: true) }
        let seconds = CMTimeGetSeconds(AVURLAsset(url: url).duration)
        if seconds.isFinite && seconds > 10.5 { return say("Видео — не длиннее 10 секунд.", error: true) }
        setBusy(true)
        VideoPrepare.prepare(source: url, small: true, started: { (_: AVAssetExportSession) -> Void in }, done: { [weak self] (result: Result<VideoPrepare.Prepared, FileCore.Failure>) -> Void in
            let bytes: Data? = (try? result.get()).flatMap { (prepared: VideoPrepare.Prepared) -> Data? in
                let data = try? Data(contentsOf: prepared.file)
                try? FileManager.default.removeItem(at: prepared.file)
                return data
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.setBusy(false)
                guard let bytes else { return self.say(VideoPrepare.failed, error: true) }
                if bytes.count > ProfilePhotoChange.videoLimit { return self.say("После обработки видео больше 8 МБ. Выбери ролик короче.", error: true) }
                let avatar = self.kind == "avatar"
                self.upload(bytes, name: "profile.mp4", mimeType: "video/mp4", failure: "Не удалось загрузить файл.") { [weak self] (attachment: [String: Any]) -> Void in
                    let id = attachment["id"] as? String ?? ""
                    self?.patch(avatar ? ["avatarVideoId": id] : ["bannerId": id], done: avatar ? "Анимированный аватар установлен." : "Баннер обновлён.", failure: "Не удалось загрузить файл.")
                }
            }
        })
    }

    // MARK: Sending

    private func fail(_ words: String) {
        setBusy(false)
        say(words, error: true)
    }

    private func upload(_ bytes: Data, name: String, mimeType: String, failure: String, then: @escaping ([String: Any]) -> Void) {
        setBusy(true)
        messenger.uploadProfileFile(bytes, name: name, mimeType: mimeType) { [weak self] (result: Result<[String: Any], ServerError>) -> Void in
            guard let self else { return }
            switch result {
            case .success(let attachment): then(attachment)
            case .failure(let error): self.fail(error.words.isEmpty ? failure : error.words)
            }
        }
    }

    private func patch(_ fields: [String: Any], done: String, failure: String) {
        setBusy(true)
        messenger.patchOwnProfile(fields) { [weak self] (result: Result<[String: Any], ServerError>) -> Void in
            guard let self else { return }
            self.setBusy(false)
            switch result {
            case .success: self.say(done, error: false)
            case .failure(let error): self.say(error.words.isEmpty ? failure : error.words, error: true)
            }
        }
    }

    private func remove() {
        let fields: [String: Any] = kind == "avatar" ? ["avatarId": NSNull(), "avatarVideoId": NSNull()] : ["bannerId": NSNull(), "bannerPreset": NSNull()]
        patch(fields, done: "", failure: "Не удалось убрать.")
    }
}

/// «Так будет выглядеть профиль»: a banner photo on the profile's head before it is uploaded.
final class BannerPreviewViewController: UIViewController {
    private let messenger: Messenger?
    private let picture: UIImage
    /// Whose head is shown when there is no account to read it from (the simulator's sample).
    private let sample: Person?
    var onSet: (() -> Void)?
    var onAgain: (() -> Void)?

    init(messenger: Messenger?, picture: UIImage, sample: Person? = nil) {
        self.messenger = messenger
        self.picture = picture
        self.sample = sample
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 28
        }
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = Theme.dark ? .dark : .light
        view.backgroundColor = Theme.page(UIColor(hex: 0x141516))
        let heading = UILabel()
        heading.attributedText = Theme.titleWords("Так будет выглядеть профиль", size: Theme.TypeSize.sheetTitle, color: Theme.text)
        heading.numberOfLines = 2
        let hero = ProfileHeroCard(frame: .zero)
        var person = sample ?? Person(id: "", username: "", displayName: "", bio: "", birthday: "", avatarColor: 0x5E7BFF, avatarId: "")
        if let messenger, let own = Person(messenger.ownProfile) { person = own }
        hero.show(person, look: person.look, base: messenger?.server.endpoint ?? "", localPicture: picture)
        let set = SettingsButton(label: "Установить баннер", icon: "checkmark")
        set.onPress = { [weak self] in
            let done = self?.onSet
            self?.dismiss(animated: true) { done?() }
        }
        let again = SettingsButton(label: "Выбрать другое", kind: .secondary, icon: "image-outline")
        again.onPress = { [weak self] in
            let next = self?.onAgain
            self?.dismiss(animated: true) { next?() }
        }
        let stack = UIStackView(arrangedSubviews: [heading, hero, set, again])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(16, after: heading)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
    }
}
